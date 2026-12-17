// BuildProject result shape (#23) end to end without an IDE: the real index.js with the real
// tools.json, the real bridge/bridge.ps1 and the real Build-TcProject. Only the IDE / DTE / Error
// List access is mocked (fixtures/build-module/TwinCATAutomation.psm1, rows in
// fixtures/build-error-list.json), so what is asserted is what an MCP client receives after the
// bridge serialised the result.
import { test, describe, after, beforeEach, afterEach } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';
import { LoggingMessageNotificationSchema, ElicitRequestSchema } from '@modelcontextprotocol/sdk/types.js';
import { START_TIMEOUT_MS } from '../lib/bridge.js';

// Client-side timeout of every tool call (#160). The first call to a fresh server waits for the
// bridge start (index.js gives up after START_TIMEOUT_MS with BRIDGE_START_TIMEOUT) and then runs
// the call itself; the SDK default request timeout (60 s) equals START_TIMEOUT_MS, so under load
// the client gave up first (MCP -32001 Request timed out) and hid the server's own result
// (measured 2026-11-06, 16 busy loops on 16 cores: index.js needed 13-20 s to start, 4 of 6 runs
// timed out). Twice START_TIMEOUT_MS leaves room for the start plus the call.
const CALL_TIMEOUT_MS = 2 * START_TIMEOUT_MS;

/**
 * The parsed result of a tool call. Every call made here reaches PowerShell, and a dispatched call
 * always carries data (bridge stampOrder adds it); an error result without data never got there
 * (bridge start failed, BRIDGE_DIED while queued, INTERNAL_ERROR). Fail with that original result
 * instead of a TypeError on body.data / body.error further down (#160).
 */
function bodyOf(res) {
  const body = JSON.parse(res.content[0].text);
  assert.ok(
    body.success === true || (body.error && body.data !== undefined),
    `result of a call that did not reach PowerShell: ${JSON.stringify(body)}`
  );
  return body;
}

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const INDEX = path.join(__dirname, '..', 'index.js');
const TOOLS_JSON = path.join(__dirname, '..', 'tools.json');
const FIXTURE_MODULE = path.join(__dirname, 'fixtures', 'build-module', 'TwinCATAutomation.psm1');
const isWin = process.platform === 'win32';

// Every server gets its own BUILD_REQUIRED state directory unless the test passes one.
const stateDirs = [];
function newStateDir() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'tcauto-state-'));
  stateDirs.push(dir);
  return dir;
}
after(async () => {
  // the shared BuildProject server is closed first (its after hook is registered below)
  if (shared) {
    await shared.close();
    shared = null;
  }
  for (const dir of stateDirs) {
    try {
      fs.rmSync(dir, { recursive: true, force: true });
    } catch {
      /* a bridge that is still exiting may hold the file; it is a temp dir */
    }
  }
});

// Diagnostics (#98): every server keeps its own stderr, the bridge stderr / log lines it forwards
// as MCP log notifications, and its exit, with ms since it was started. A failing test prints
// them for the servers that ran during that test, so a flaky failure says why the server or the
// bridge went away (CI only showed "Connection closed" / MODULE_IMPORT_FAILED without a reason).
// Shared servers (started by an earlier test) contribute the lines of the failing test's time span.
const servers = [];
let testStartedAt = 0;
beforeEach(() => {
  testStartedAt = Date.now();
});
afterEach((t) => {
  if (t.passed) return;
  for (const s of servers) {
    const lines = s.lines.filter((l) => l.at >= testStartedAt);
    if (!lines.length) continue;
    t.diagnostic(`[diag] ${s.label} (pid ${s.pid ?? '?'}), ms since its start:`);
    for (const l of lines) t.diagnostic(`[diag]   ${new Date(l.at).toISOString()} +${l.at - s.t0} ms ${l.text}`);
  }
});

async function startServer(scenario, extraEnv = {}) {
  const diag = { label: `server '${scenario}'`, t0: Date.now(), pid: null, lines: [] };
  servers.push(diag);
  const note = (text) => {
    diag.lines.push({ at: Date.now(), text });
    if (diag.lines.length > 300) diag.lines.splice(0, diag.lines.length - 300);
  };
  const transport = new StdioClientTransport({
    command: process.execPath,
    args: [INDEX],
    env: {
      ...process.env,
      TWINCAT_MODULE_PATH: FIXTURE_MODULE,
      TWINCAT_MCP_TOOLS_JSON: TOOLS_JSON,
      TWINCAT_MCP_MODAL_PROBE: '0',
      TCAUTO_TEST_BUILD_SCENARIO: scenario,
      TCAUTO_STATE_DIR: extraEnv.TCAUTO_STATE_DIR ?? newStateDir(),
      ...extraEnv
    },
    stderr: 'pipe'
  });
  // Read the piped stderr (it was never read before: the lines were lost, #98).
  if (transport.stderr) readline.createInterface({ input: transport.stderr, crlfDelay: Infinity }).on('line', (l) => note(`stderr: ${l}`));
  // #258: this client shows confirmation forms and the user approves every one (the gate itself: consent.test.js)
  const client = new Client({ name: 'build-result-test', version: '0.0.0' }, { capabilities: { elicitation: {} } });
  client.setRequestHandler(ElicitRequestSchema, async () => ({ action: 'accept', content: { decision: 'approve' } }));
  // bridge stderr reaches the client as 'error' log notifications (index.js onStderr)
  client.setNotificationHandler(LoggingMessageNotificationSchema, (n) => note(`log ${n.params.level}: ${JSON.stringify(n.params.data)}`));
  client.onclose = () => note('MCP connection closed');
  note('spawning index.js');
  try {
    await client.connect(transport);
  } catch (err) {
    note(`connect failed: ${err?.message ?? err}`);
    throw err;
  }
  diag.pid = transport.pid;
  note(`connected (server pid ${transport.pid})`);
  const callTool = client.callTool.bind(client);
  client.callTool = (params, resultSchema, options) => callTool(params, resultSchema, { timeout: CALL_TIMEOUT_MS, ...options });
  // exit code / signal of index.js (SDK-internal ChildProcess; diagnostics only)
  transport._process?.once?.('exit', (code, signal) => note(`index.js exited (code ${code}, signal ${signal})`));
  return client;
}

// One server for all BuildProject scenarios; the scenario is switched through a file the fixture
// reads at every build (fewer parallel powershell.exe next to the timing-sensitive probe tests).
let shared = null;
let scenarioFile = null;
async function build(scenario, args = {}) {
  if (!shared) {
    scenarioFile ??= path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'tcauto-build-')), 'scenario.txt');
    fs.writeFileSync(scenarioFile, scenario);
    shared = await startServer(scenario, { TCAUTO_TEST_BUILD_SCENARIO_FILE: scenarioFile });
  }
  fs.writeFileSync(scenarioFile, scenario);
  return callShared('BuildProject', args);
}
/** Any tool on the shared server (started by the first build()). */
async function callShared(name, args = {}) {
  if (!shared) await build('clean');
  const server = shared;
  const res = await dropOnThrow(
    () => server.callTool({ name, arguments: args }),
    () => {
      if (shared === server) shared = null;
      return server;
    }
  );
  return { res, body: bodyOf(res) };
}

/**
 * Run a call on a shared server; when it throws (MCP timeout, connection closed) the server is
 * closed and forgotten, so the next test starts a fresh one (#160). The bridge of a timed-out call
 * is still busy with it: the next test on that server got its leftovers instead of its own result
 * (TypeError on b.data), which hid the first failure behind a chain of follow-up failures.
 * forget() unsets the shared reference and returns the client to close.
 */
async function dropOnThrow(fn, forget) {
  try {
    return await fn();
  } catch (err) {
    const client = forget();
    await client?.close().catch(() => {});
    throw err;
  }
}
after(async () => {
  if (shared) await shared.close();
  if (scenarioFile) fs.rmSync(path.dirname(scenarioFile), { recursive: true, force: true });
});

test('tools.json BuildProject description names the #23 / #45 fields and the AllowUnresolvedLibrary input', () => {
  const tools = JSON.parse(fs.readFileSync(TOOLS_JSON, 'utf8'));
  const list = Array.isArray(tools) ? tools : tools.tools;
  const bp = list.find((t) => t.name === 'BuildProject');
  // #310: details moved to the guide topic the description names (GetGuide('change-code'))
  const doc = bp.description + fs.readFileSync(path.join(__dirname, '..', 'guide', 'change-code.md'), 'utf8');
  for (const field of ['data.errors', 'data.libraryErrors', 'data.libraryErrorItems', 'category', 'decidedBy', 'LIBRARY_UNRESOLVED', 'codeVerified', 'data.disabledProjects', 'EXPECTED_PROJECT_DISABLED']) {
    assert.ok(doc.includes(field), `BuildProject description / guide mentions ${field}`);
  }
  assert.equal(bp.inputSchema.properties.AllowUnresolvedLibrary.type, 'boolean');
});

describe('BuildProject through the real bridge (mock IDE)', { skip: !isWin && 'Windows only (powershell.exe bridge)' }, () => {
  test('no Error List rows: success, errors 0, libraryErrors 0, codeVerified true', async () => {
    const { res, body } = await build('clean');
    assert.notEqual(res.isError, true, JSON.stringify(body));
    assert.equal(body.success, true);
    assert.equal(body.data.buildSucceeded, true);
    assert.equal(body.data.errors, 0);
    assert.equal(body.data.libraryErrors, 0);
    assert.equal(body.data.codeVerified, true);
    assert.equal(body.data.warningCode, undefined);
  });

  test('library rows only (TwinCAT_Festo shape, #45): LIBRARY_UNRESOLVED, not a success; errors 0, libraryErrors 7, every row category library', async () => {
    const { res, body } = await build('library-only');
    assert.equal(res.isError, true, JSON.stringify(body));
    assert.equal(body.success, false);
    assert.equal(body.error.code, 'LIBRARY_UNRESOLVED');
    assert.match(body.error.message, /7 unresolved library error\(s\), so the PLC code may not have been compiled/);
    assert.match(body.error.hint, /Library Manager/);
    const d = body.data;
    assert.equal(d.buildSucceeded, null, 'never true while the code may not have been compiled');
    assert.equal(d.codeVerified, false);
    assert.equal(d.failedProjects, 0);
    assert.equal(d.decidedBy, 'LastBuildInfo');
    assert.equal(d.projects[0].status, 'unknown');
    assert.equal(d.coverageComplete, false);
    assert.equal(d.errors, 0, 'Library Manager rows are not code errors');
    assert.equal(d.libraryErrors, 7);
    assert.equal(d.libraryErrorItems.length, 7);
    assert.equal(d.errorItems.length, 7, 'errorItems keeps every row');
    assert.deepEqual([...new Set(d.errorItems.map((i) => i.category))], ['library']);
    assert.deepEqual(d.codeErrors, []);
    assert.equal(d.libraryErrorItems[0].file, 'plc.Library Manager');
    assert.match(d.libraryErrorItems[0].description, /Could not open library/);
  });

  test('library rows only + AllowUnresolvedLibrary: success with warningCode LIBRARY_UNRESOLVED, codeVerified false', async () => {
    const { res, body } = await build('library-only', { AllowUnresolvedLibrary: true });
    assert.notEqual(res.isError, true, JSON.stringify(body));
    assert.equal(body.success, true);
    assert.equal(body.data.buildSucceeded, true);
    assert.equal(body.data.codeVerified, false);
    assert.equal(body.data.warningCode, 'LIBRARY_UNRESOLVED');
    assert.match(body.data.libraryWarning, /may not have been compiled/);
    assert.equal(body.data.errors, 0);
    assert.equal(body.data.libraryErrors, 7);
    // #61: accepted, but never a complete build - BUILD_REQUIRED stays recorded
    assert.equal(body.data.completeBuild, false);
    assert.match(body.data.buildRequired, /completeBuild=false, warningCodes=\[LIBRARY_UNRESOLVED\]/);
  });

  test('plus one C0046: BUILD_FAILED, errors 1, libraryErrors 7, the C0046 row category code', async () => {
    const { res, body } = await build('c0046');
    assert.equal(res.isError, true);
    assert.equal(body.success, false);
    assert.equal(body.error.code, 'BUILD_FAILED');
    assert.match(body.error.message, /^Build failed: 1 code error\(s\) \(\+7 library\)\. C0046 /);
    const d = body.data;
    assert.equal(d.buildSucceeded, false);
    assert.equal(d.decidedBy, 'LastBuildInfo');
    assert.equal(d.errors, 1);
    assert.equal(d.libraryErrors, 7);
    assert.equal(d.libraryErrorItems.length, 7);
    assert.equal(d.errorItems.length, 8);
    const code = d.errorItems.filter((i) => i.category === 'code');
    assert.equal(code.length, 1);
    assert.equal(code[0].code, 'C0046');
    assert.equal(code[0].line, 12);
    assert.deepEqual(d.codeErrors.map((i) => i.code), ['C0046']);
    assert.equal(d.projects[0].status, 'failed');
  });

  test('LastBuildInfo unreadable: decided by the Error List, library rows do not fail it, the C0046 row does', async () => {
    const { body } = await build('no-lbi');
    assert.equal(body.success, false);
    assert.equal(body.error.code, 'BUILD_FAILED');
    assert.equal(body.data.failedProjects, null);
    assert.equal(body.data.decidedBy, 'ErrorList');
    assert.equal(body.data.errors, 1);
    assert.equal(body.data.libraryErrors, 7);
  });

  test('LastBuildInfo unreadable + library rows only: decided by the Error List, still LIBRARY_UNRESOLVED', async () => {
    const { body } = await build('no-lbi-library');
    assert.equal(body.success, false);
    assert.equal(body.error.code, 'LIBRARY_UNRESOLVED');
    assert.equal(body.data.failedProjects, null);
    assert.equal(body.data.decidedBy, 'ErrorList');
    assert.equal(body.data.buildSucceeded, null);
  });

  test('Error List unreadable (LastBuildInfo 0): success with warningCode CODE_NOT_VERIFIED, codeVerified null, libraryErrors null', async () => {
    const { res, body } = await build('errorlist-unavailable');
    assert.notEqual(res.isError, true, JSON.stringify(body));
    assert.equal(body.success, true);
    assert.equal(body.data.errorListError, 'ERRORLIST_UNAVAILABLE');
    assert.equal(body.data.codeVerified, null);
    assert.equal(body.data.libraryErrors, null);
    assert.equal(body.data.errors, 0, 'falls back to failedProjects');
    assert.equal(body.data.warningCode, 'CODE_NOT_VERIFIED');
    assert.deepEqual(body.data.warningCodes, ['CODE_NOT_VERIFIED']);
    assert.match(body.data.warning, /Error List could not be read \(ERRORLIST_UNAVAILABLE\)/);
  });

  test('CheckAllObjects (#279): True + Error List unreadable is passed null + CODE_NOT_VERIFIED, readable is passed true', async () => {
    await build('errorlist-unavailable');
    const { res, body } = await callShared('CheckAllObjects', { PlcProjectPath: 'plc' });
    assert.notEqual(res.isError, true, JSON.stringify(body));
    assert.equal(body.success, true);
    assert.equal(body.data.passed, null, JSON.stringify(body.data));
    assert.equal(body.data.codeVerified, null);
    assert.equal(body.data.checkReturned, true);
    assert.deepEqual(body.data.warningCodes, ['CODE_NOT_VERIFIED']);
    assert.match(body.data.warning, /not a pass/);
    await build('clean');
    const ok = (await callShared('CheckAllObjects', { PlcProjectPath: 'plc' })).body;
    assert.equal(ok.success, true, JSON.stringify(ok));
    assert.equal(ok.data.passed, true);
    assert.equal(ok.data.codeVerified, true);
    assert.equal(ok.data.treeScan.complete, true);
    assert.equal(ok.data.treeScan.nodes, 2);
    assert.deepEqual(ok.data.unloadedObjects, []);
  });

  test('CheckAllObjects (#279): True, clean Error List, but an object with item type 0 in the project tree is PROJECT_LOAD_ERRORS', async () => {
    await build('unloaded-object');
    const { body } = await callShared('CheckAllObjects', { PlcProjectPath: 'plc' });
    assert.equal(body.success, false, JSON.stringify(body));
    assert.equal(body.error.code, 'PROJECT_LOAD_ERRORS');
    assert.equal(body.data.passed, false);
    assert.deepEqual(body.data.unloadedObjects, ['TIPC^plc^plc Project^FB_Broken']);
  });

  test('code row with a file but no line (unknown UI language): success with CODE_NOT_VERIFIED, codeVerified false', async () => {
    const { body } = await build('unlocated-code');
    assert.equal(body.success, true);
    assert.equal(body.data.errorItems[0].category, 'code');
    assert.equal(body.data.errors, 1);
    assert.equal(body.data.codeVerified, false);
    assert.equal(body.data.warningCode, 'CODE_NOT_VERIFIED');
    assert.match(body.data.warning, /1 code row\(s\) without a line number/);
  });

  test('library rows + a code row without a line + AllowUnresolvedLibrary: warningCodes LIBRARY_UNRESOLVED then CODE_NOT_VERIFIED (#56)', async () => {
    const { body } = await build('library-unlocated', { AllowUnresolvedLibrary: true });
    assert.equal(body.success, true, JSON.stringify(body));
    assert.deepEqual(body.data.warningCodes, ['LIBRARY_UNRESOLVED', 'CODE_NOT_VERIFIED']);
    assert.equal(body.data.warningCode, 'LIBRARY_UNRESOLVED');
    assert.equal(body.data.codeVerified, false);
    assert.equal(body.data.completeBuild, false, 'an AllowUnresolvedLibrary build is never complete (#61)');
    assert.match(body.data.buildRequired, /completeBuild=false, warningCodes=\[LIBRARY_UNRESOLVED, CODE_NOT_VERIFIED\]/);
  });

  test('build-summary row without file: category other, not counted in errors, shown in the failure message', async () => {
    const { body } = await build('other-row');
    assert.equal(body.error.code, 'BUILD_FAILED');
    assert.equal(body.data.errors, 0);
    assert.equal(body.data.libraryErrors, 7);
    const other = body.data.errorItems.filter((i) => i.category === 'other');
    assert.equal(other.length, 1);
    assert.match(body.error.message, /^Build failed: 0 code error\(s\) \(\+7 library\)\. Build of project 'plc' failed/);
  });

  test('skipped PLC project + library rows + AllowUnresolvedLibrary: warningCodes keep both, warningCode is the skipped one', async () => {
    const { body } = await build('skipped-library', { AllowUnresolvedLibrary: true });
    assert.equal(body.success, true);
    assert.deepEqual(body.data.warningCodes, ['PROJECT_SKIPPED_BY_CONFIGURATION', 'LIBRARY_UNRESOLVED']);
    assert.equal(body.data.warningCode, 'PROJECT_SKIPPED_BY_CONFIGURATION');
    assert.deepEqual(body.data.skippedProjects, ['plc2']);
    assert.match(body.data.libraryWarning, /may not have been compiled/);
  });

  test('ExpectedProject + library rows only: LIBRARY_UNRESOLVED (not BUILD_COVERAGE_UNKNOWN)', async () => {
    const { body } = await build('library-only', { ExpectedProject: ['plc'] });
    assert.equal(body.success, false);
    assert.equal(body.error.code, 'LIBRARY_UNRESOLVED');
    assert.deepEqual(body.data.expectedProjects, ['plc']);
  });

  // #58: TwinCAT_Festo on VS2022, Release|TwinCAT OS (x64) -> project TwinCAT OS (ARMT2), ShouldBuild false
  test('every PLC project skipped: codeVerified false, warningCodes add CODE_NOT_VERIFIED, solution (not project) platform', async () => {
    const { res, body } = await build('all-skipped');
    assert.notEqual(res.isError, true, JSON.stringify(body));
    assert.equal(body.success, true, 'XAE says Build succeeded; the warnings carry the gap');
    const d = body.data;
    assert.equal(d.codeVerified, false, 'no PLC code was compiled, so it is not verified');
    assert.deepEqual(d.warningCodes, ['PROJECT_SKIPPED_BY_CONFIGURATION', 'CODE_NOT_VERIFIED']);
    assert.equal(d.warningCode, 'PROJECT_SKIPPED_BY_CONFIGURATION');
    assert.equal(d.coverageComplete, false);
    assert.deepEqual(d.skippedProjects, ['plc']);
    assert.equal(d.projects[0].status, 'skipped');
    assert.equal(d.projects[0].platform, 'TwinCAT OS (ARMT2)', 'project platform stays per project');

    const ide = (await callShared('GetIdeInfo')).body;
    assert.equal(ide.success, true, JSON.stringify(ide));
    assert.equal(d.solutionPlatform, ide.data.solutionPlatform, 'same reading as GetIdeInfo');
    assert.equal(d.solutionConfiguration, `${ide.data.solutionConfiguration}|${ide.data.solutionPlatform}`);
    assert.equal(d.solutionConfiguration, 'Release|TwinCAT RT (x64)');
    assert.doesNotMatch(d.solutionConfiguration, /ARMT2/, 'not the project platform');
    assert.equal(d.projectPlatform, 'TwinCAT OS (ARMT2)');
    assert.equal(d.projectPlatform, ide.data.projectPlatform);
    assert.match(d.warning, /active solution configuration 'Release\|TwinCAT RT \(x64\)'/);
  });

  test('one of two PLC projects skipped: codeVerified false and CODE_NOT_VERIFIED as well', async () => {
    const { body } = await build('skipped');
    assert.equal(body.success, true);
    assert.equal(body.data.codeVerified, false);
    assert.deepEqual(body.data.warningCodes, ['PROJECT_SKIPPED_BY_CONFIGURATION', 'CODE_NOT_VERIFIED']);
    assert.deepEqual(body.data.projects.map((p) => [p.name, p.status]), [['plc', 'built'], ['plc2', 'skipped']]);
    assert.deepEqual(body.data.disabledProjects, [], 'an enabled skipped project is not disabled (#104)');
    assert.equal(body.data.completeBuild, false);
  });

  // #104: a PLC project disabled in the .tsproj (Disabled="true") and not built is no coverage gap
  test('disabled + skipped PLC project: status disabled, not skipped, completeBuild true, no warning', async () => {
    const { res, body } = await build('disabled-skipped');
    assert.notEqual(res.isError, true, JSON.stringify(body));
    const d = body.data;
    assert.equal(body.success, true);
    assert.deepEqual(d.projects.map((p) => [p.name, p.status, p.disabled]), [['plc', 'built', false], ['plc2', 'disabled', true]]);
    assert.deepEqual(d.disabledProjects, ['plc2']);
    assert.deepEqual(d.skippedProjects, []);
    assert.equal(d.coverageComplete, true);
    assert.equal(d.codeVerified, true);
    assert.equal(d.completeBuild, true);
    assert.equal(d.warningCode, undefined);
    assert.equal(d.buildRequired, undefined);
    assert.equal(d.disabledCheckError, undefined);
    assert.equal(d.disabledMatchBy, 'name', 'the fixture PLC nodes have no ProjectPath');
  });

  test('enabled skipped + disabled skipped: only the enabled one is a gap (PROJECT_SKIPPED_BY_CONFIGURATION, completeBuild false)', async () => {
    const { res, body } = await build('mixed-skipped');
    assert.notEqual(res.isError, true, JSON.stringify(body));
    const d = body.data;
    assert.equal(body.success, true);
    assert.deepEqual(d.projects.map((p) => [p.name, p.status, p.disabled]), [['plc', 'built', false], ['plc2', 'skipped', false], ['plc3', 'disabled', true]]);
    assert.deepEqual(d.skippedProjects, ['plc2']);
    assert.deepEqual(d.disabledProjects, ['plc3']);
    assert.deepEqual(d.warningCodes, ['PROJECT_SKIPPED_BY_CONFIGURATION', 'CODE_NOT_VERIFIED']);
    assert.match(d.warning, /plc2/);
    assert.doesNotMatch(d.warning, /plc3/);
    assert.equal(d.coverageComplete, false);
    assert.equal(d.completeBuild, false);
    assert.match(d.buildRequired, /completeBuild=false/);
  });

  test('ExpectedProject naming a disabled PLC project: EXPECTED_PROJECT_DISABLED, build not started', async () => {
    const { res, body } = await build('disabled-skipped', { ExpectedProject: ['plc', 'plc2'] });
    assert.equal(res.isError, true, JSON.stringify(body));
    assert.equal(body.error.code, 'EXPECTED_PROJECT_DISABLED');
    assert.match(body.error.message, /plc2 are disabled/);
    assert.match(body.error.hint, /disabled/);
    assert.deepEqual(body.data.disabledProjects, ['plc2']);
    assert.equal(body.data.buildSec, undefined, 'the build was not started');
  });

  test('PLC project list not readable (coverageError): codeVerified null, CODE_NOT_VERIFIED', async () => {
    const { body } = await build('coverage-error');
    assert.equal(body.success, true, JSON.stringify(body));
    assert.equal(body.data.codeVerified, null);
    assert.equal(body.data.coverageComplete, false);
    assert.match(body.data.coverageError, /not readable/);
    assert.deepEqual(body.data.warningCodes, ['CODE_NOT_VERIFIED']);
    assert.match(body.data.warning, /PLC project list of the active solution configuration could not be read/);
  });

  test("solution platform only from a SolutionContext (platformSource 'context'): solutionConfiguration is the name only", async () => {
    const { body } = await build('context-platform');
    assert.equal(body.success, true);
    assert.equal(body.data.platformSource, 'context');
    assert.equal(body.data.solutionConfiguration, 'Release', 'no project platform appended');
    assert.equal(body.data.codeVerified, true);
  });

  test('complete build: codeVerified stays true, solutionConfiguration / solutionPlatform from the solution', async () => {
    const { body } = await build('clean');
    assert.equal(body.data.codeVerified, true);
    assert.equal(body.data.coverageComplete, true);
    assert.equal(body.data.solutionConfiguration, 'Release|TwinCAT RT (x64)');
    assert.equal(body.data.solutionPlatform, 'TwinCAT RT (x64)');
    assert.equal(body.data.platformSource, 'ActiveConfig');
    assert.equal(body.data.completeBuild, true);
    assert.equal(body.data.warningCodes, undefined);
  });
});

// #57 through the real bridge.ps1 and the real Get-TcSymbols / Read-TcVariable (ADS mocked in the
// fixture module): array data must reach the client element for element.
describe('GetIdeModalDialog through the real bridge: an incomplete scan is not "no dialog" (#42)', { skip: !isWin && 'Windows only (powershell.exe bridge)' }, () => {
  async function modal(scenario, args) {
    if (!shared) await build('clean');
    fs.writeFileSync(scenarioFile, scenario);
    try {
      return (await callShared('GetIdeModalDialog', args)).body;
    } finally {
      fs.writeFileSync(scenarioFile, 'clean');
    }
  }
  test('complete scan, no dialog: success, scanComplete true, dialog null', async () => {
    const r = await modal('clean', { ProcessId: 4242 });
    assert.equal(r.success, true, JSON.stringify(r));
    assert.equal(r.data.scanComplete, true);
    assert.equal(r.data.dialog, null);
  });
  test('scan did not finish: MODAL_SCAN_INCOMPLETE, scanComplete false, modalScan; prepare capped below the tool timeout', async () => {
    const r = await modal('modal-incomplete', { ProcessId: 4242, TimeoutSec: 60 });
    assert.equal(r.success, false, JSON.stringify(r));
    assert.equal(r.error.code, 'MODAL_SCAN_INCOMPLETE');
    // the server rewrites cmdlet names in hints to tool names
    assert.match(r.error.hint, /GetIdeModalDialog TimeoutSec=60/);
    assert.equal(r.data.ideProcessId, 4242);
    assert.equal(r.data.scanComplete, false);
    assert.equal(r.data.dialog, null);
    assert.equal(r.data.modalScan.reason, 'timeout');
    assert.equal(r.data.modalScan.timeoutSec, 60);
    // 90 s tool timeout - 15 s margin - 60 s scan = 15 s preparation cap
    assert.match(r.data.modalScan.message, /timeout=60 prepare=15\)/);
    const d = await modal('modal-incomplete', { ProcessId: 4242 });
    assert.match(d.data.modalScan.message, /timeout=5 prepare=60\)/);
  });
  test('scan throws: MODAL_SCAN_INCOMPLETE with reason error, the bridge survives', async () => {
    const r = await modal('modal-throws', { ProcessId: 4242 });
    assert.equal(r.success, false, JSON.stringify(r));
    assert.equal(r.error.code, 'MODAL_SCAN_INCOMPLETE');
    assert.equal(r.data.scanComplete, false);
    assert.equal(r.data.modalScan.reason, 'error');
    assert.match(r.data.modalScan.message, /UIA scan exploded/);
    const again = await modal('clean', { ProcessId: 4242 });
    assert.equal(again.success, true, 'same bridge answers again');
  });
});

describe('array data through the real bridge (GetSymbols / ReadVariable, #57)', { skip: !isWin && 'Windows only (powershell.exe bridge)' }, () => {
  test('GetSymbols returns every symbol as an array, also for one match and for none', async () => {
    const many = (await callShared('GetSymbols', { Filter: 'MAIN*' })).body;
    assert.equal(many.success, true, JSON.stringify(many));
    assert.ok(Array.isArray(many.data), `data must be an array: ${JSON.stringify(many)}`);
    assert.deepEqual(many.data.map((s) => s.path), ['MAIN.nCounter', 'MAIN.bRun', 'MAIN.fSpeed']);
    assert.deepEqual(many.data[1], { path: 'MAIN.bRun', type: 'BOOL', size: 1, comment: 'run flag' });
    assert.ok(Number.isInteger(many.order.seq) && many.order.seq > 0, 'execution order at the top level');

    const one = (await callShared('GetSymbols', { Filter: 'GVL' })).body;
    assert.ok(Array.isArray(one.data), `one match is still an array: ${JSON.stringify(one)}`);
    assert.deepEqual(one.data.map((s) => s.path), ['GVL.nMode']);

    const none = (await callShared('GetSymbols', { Filter: 'NoSuchSymbol' })).body;
    assert.equal(none.success, true);
    assert.deepEqual(none.data, [], `no match is an empty array: ${JSON.stringify(none)}`);
  });

  test('ReadVariable with several paths returns every entry; the missing one carries its error', async () => {
    const r = (await callShared('ReadVariable', { Path: ['MAIN.nCounter', 'MAIN.nMissing'] })).body;
    // #60: a failed path fails closed; data still holds every entry, partial / failedPaths at the top level
    assert.equal(r.success, false, JSON.stringify(r));
    assert.equal(r.error.code, 'PARTIAL_READ_FAILED');
    assert.equal(r.partial, true);
    assert.deepEqual(r.failedPaths, ['MAIN.nMissing']);
    assert.ok(Array.isArray(r.data), `data must be an array: ${JSON.stringify(r)}`);
    assert.equal(r.data.length, 2);
    assert.equal(r.data[0].path, 'MAIN.nCounter');
    assert.equal(r.data[0].value, 7);
    assert.equal(r.data[1].path, 'MAIN.nMissing');
    assert.match(r.data[1].error, /not found/);
    assert.ok(Number.isInteger(r.order.seq));

    const both = (await callShared('ReadVariable', { Path: ['MAIN.nCounter', 'MAIN.nCounter'] })).body;
    assert.equal(both.success, true, JSON.stringify(both));
    assert.equal(both.partial, false);
    assert.deepEqual(both.failedPaths, []);
    assert.ok(Array.isArray(both.data) && both.data.length === 2);

    const single = (await callShared('ReadVariable', { Path: ['MAIN.nCounter'] })).body;
    assert.equal(single.data.path, 'MAIN.nCounter', 'one path: data is the entry object');
    assert.equal(single.data.seq, single.order.seq);
  });
});

describe('EnableConfig after a platform switch whose build stops at LIBRARY_UNRESOLVED (#45)', { skip: !isWin && 'Windows only (powershell.exe bridge)' }, () => {
  test('switch + LIBRARY_UNRESOLVED, then BUILD_REQUIRED until a build succeeds, then the activation is attempted', async () => {
    const stateDir = newStateDir();
    const scenarioFile = path.join(newStateDir(), 'scenario.txt');
    fs.writeFileSync(scenarioFile, 'library-only');
    const client = await startServer('library-only', { TCAUTO_STATE_DIR: stateDir, TCAUTO_TEST_BUILD_SCENARIO_FILE: scenarioFile });
    const call = async (name, args = {}) => bodyOf(await client.callTool({ name, arguments: args }));
    try {
      // 1. target says TwinCAT OS (x64), solution is TwinCAT RT (x64): platform-fix, then the build fails
      const first = await call('EnableConfig', { Force: true });
      assert.equal(first.success, false);
      assert.equal(first.error.code, 'LIBRARY_UNRESOLVED', JSON.stringify(first.error));
      assert.match(first.error.message, /platform switch to 'TwinCAT OS \(x64\)' failed \(the solution platform stays switched/);
      assert.match(first.error.hint, /A complete BuildProject \(data\.completeBuild = true: coverageComplete and codeVerified = true\) must succeed before EnableConfig activates again \(with unresolved libraries: install them/);
      assert.doesNotMatch(first.error.hint, /BuildProject AllowUnresolvedLibrary=true\)/);
      assert.deepEqual(first.data.steps.map((s) => [s.step, s.ok]), [['platform-fix', true], ['platform-fix-build', false]]);

      // 2. platforms are equal now, so no rebuild would happen: refused instead of activating old output
      const second = await call('EnableConfig', { Force: true });
      assert.equal(second.error.code, 'BUILD_REQUIRED', JSON.stringify(second.error));
      assert.match(second.error.message, /switched from 'Release\|TwinCAT RT \(x64\)' to 'Release\|TwinCAT OS \(x64\)'/);
      assert.ok(!second.data.steps.some((s) => s.step === 'set-config'), 'nothing activated');
      assert.ok(fs.existsSync(path.join(stateDir, 'build-required.json')), 'state is a file');

      // 2b. the state survives a new server / bridge / module import (already switched platform)
      const other = await startServer('library-only', { TCAUTO_STATE_DIR: stateDir, TCAUTO_TEST_PLATFORM: 'TwinCAT OS (x64)' });
      try {
        const again = bodyOf(await other.callTool({ name: 'EnableConfig', arguments: { Force: true } }));
        assert.equal(again.error.code, 'BUILD_REQUIRED', JSON.stringify(again.error));
      } finally {
        await other.close();
      }

      // 3. an accepted AllowUnresolvedLibrary build does NOT clear it (#61): still nothing activated
      const accepted = await call('BuildProject', { AllowUnresolvedLibrary: true });
      assert.equal(accepted.success, true);
      assert.equal(accepted.data.completeBuild, false);
      const still = await call('EnableConfig', { Force: true });
      assert.equal(still.error.code, 'BUILD_REQUIRED', JSON.stringify(still.error));
      assert.ok(!still.data.steps.some((s) => s.step === 'set-config'), 'nothing activated after the accepted build');
      assert.ok(fs.existsSync(path.join(stateDir, 'build-required.json')), 'state kept after the accepted build');

      // 4. a complete build (libraries installed) clears it; EnableConfig then gets to set-config (mock runtime fails there)
      fs.writeFileSync(scenarioFile, 'clean');
      const build = await call('BuildProject');
      assert.equal(build.success, true);
      assert.equal(build.data.completeBuild, true);
      const third = await call('EnableConfig', { Force: true });
      assert.equal(third.error.code, 'FIXTURE_NO_RUNTIME', JSON.stringify(third.error));
      assert.ok(third.data.steps.some((s) => s.step === 'set-config'));
      assert.ok(!fs.existsSync(path.join(stateDir, 'build-required.json')), 'state file removed after the complete build');
    } finally {
      await client.close();
    }
  });

  test('RunLifecycle stops at BuildProject LIBRARY_UNRESOLVED with the install-the-library hint (#61)', async () => {
    const client = await startServer('library-only');
    try {
      const r = bodyOf(await client.callTool({ name: 'RunLifecycle', arguments: {} }));
      assert.equal(r.success, false);
      assert.equal(r.data.failedStep, 'BuildProject');
      assert.equal(r.error.code, 'LIBRARY_UNRESOLVED');
      assert.match(r.error.hint, /Library Manager/);
      assert.match(r.error.hint, /a build with unresolved libraries is never activated \(#61\)/);
      assert.doesNotMatch(r.error.hint, /RunLifecycle AllowUnresolvedLibrary=true/);
    } finally {
      await client.close();
    }
  });

  test('a build with a PLC project skipped by the configuration does not clear BUILD_REQUIRED', async () => {
    const client = await startServer('skipped');
    try {
      // the platform-fix-build succeeds, but plc2 is skipped: its output is still the old platform's
      const r = bodyOf(await client.callTool({ name: 'EnableConfig', arguments: { Force: true } }));
      assert.equal(r.error.code, 'BUILD_REQUIRED', JSON.stringify(r.error));
      // #61: the incomplete platform-fix-build itself stops the cycle, before set-config
      assert.deepEqual(r.data.steps.map((s) => [s.step, s.ok]), [['platform-fix', true], ['platform-fix-build', false]]);
      const b = bodyOf(await client.callTool({ name: 'BuildProject', arguments: {} }));
      assert.equal(b.success, true);
      assert.equal(b.data.warningCode, 'PROJECT_SKIPPED_BY_CONFIGURATION');
      const again = bodyOf(await client.callTool({ name: 'EnableConfig', arguments: { Force: true } }));
      assert.equal(again.error.code, 'BUILD_REQUIRED');
    } finally {
      await client.close();
    }
  });

  // A successful build that proves nothing about the PLC code must not clear BUILD_REQUIRED either.
  // The BUILD_REQUIRED message and the platform-fix-build step say why the build did not count.
  const verdict = {
    'coverage-error': /completeBuild=false, codeVerified=null, coverageComplete=false, warningCodes=\[CODE_NOT_VERIFIED\]/,
    'errorlist-unavailable': /completeBuild=false, codeVerified=null, coverageComplete=true, warningCodes=\[CODE_NOT_VERIFIED\]/,
    'unlocated-code': /completeBuild=false, codeVerified=false, coverageComplete=true, warningCodes=\[CODE_NOT_VERIFIED\]/,
    'no-plc': /completeBuild=false, codeVerified=false, coverageComplete=false, warningCodes=\[CODE_NOT_VERIFIED\]/
  };
  for (const scenario of Object.keys(verdict)) {
    test(`a successful build with ${scenario} (codeVerified not true) does not clear BUILD_REQUIRED and says why`, async () => {
      const client = await startServer(scenario);
      try {
        const r = bodyOf(await client.callTool({ name: 'EnableConfig', arguments: { Force: true } }));
        assert.equal(r.error.code, 'BUILD_REQUIRED', JSON.stringify(r.error));
        // #61: the incomplete platform-fix-build stops the cycle itself (BUILD_REQUIRED, before set-config)
        assert.deepEqual(r.data.steps.map((s) => [s.step, s.ok]), [['platform-fix', true], ['platform-fix-build', false]]);
        assert.match(r.data.steps[1].detail, verdict[scenario], 'platform-fix-build detail');
        assert.match(r.error.message, /did not prove that the PLC code was compiled \(codeVerified=/);
        assert.match(r.error.message, verdict[scenario]);
        assert.match(r.error.hint, /data\.completeBuild = true/);
        assert.match(r.error.hint, /build-required\.json/, 'hint names the manual release');
        const b = bodyOf(await client.callTool({ name: 'BuildProject', arguments: {} }));
        assert.equal(b.success, true);
        assert.notEqual(b.data.codeVerified, true);
        assert.equal(b.data.completeBuild, false);
        assert.ok(b.data.warningCodes.includes('CODE_NOT_VERIFIED'));
        const again = bodyOf(await client.callTool({ name: 'EnableConfig', arguments: { Force: true } }));
        assert.equal(again.error.code, 'BUILD_REQUIRED');
        assert.match(again.error.message, verdict[scenario], 'a separate BuildProject is reported too');
      } finally {
        await client.close();
      }
    });
  }

  test('EnableConfig and RunTestCycle have no AllowUnresolvedLibrary input (#61)', () => {
    const tools = JSON.parse(fs.readFileSync(TOOLS_JSON, 'utf8'));
    const list = Array.isArray(tools) ? tools : tools.tools;
    for (const name of ['EnableConfig', 'RunTestCycle']) {
      const t = list.find((x) => x.name === name);
      assert.equal(t.inputSchema.properties.AllowUnresolvedLibrary, undefined, name);
    }
  });
});

// #56 point 5: a build that was not a complete success is remembered per solution (no platform
// switch involved: the fixture platform already equals the target's), so EnableConfig and PlcLogin
// refuse until a complete build. Measured case: 4024 Festo, LIBRARY_UNRESOLVED, then EnableConfig
// Force=true activated, downloaded and returned success without a warning (2026-10-26).
describe('BUILD_REQUIRED after a build that was not a complete success (#56)', { skip: !isWin && 'Windows only (powershell.exe bridge)' }, () => {
  async function serverWithoutSwitch(scenario, extraEnv = {}) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'tcauto-b56-'));
    stateDirs.push(dir);
    const scenarioFile = path.join(dir, 'scenario.txt');
    fs.writeFileSync(scenarioFile, scenario);
    const stateDir = extraEnv.TCAUTO_STATE_DIR ?? path.join(dir, 'state');
    const client = await startServer(scenario, {
      TCAUTO_TEST_PLATFORM: 'TwinCAT OS (x64)',
      TCAUTO_TEST_BUILD_SCENARIO_FILE: scenarioFile,
      ...extraEnv,
      TCAUTO_STATE_DIR: stateDir
    });
    const call = async (name, args = {}) => bodyOf(await client.callTool({ name, arguments: args }));
    return { client, call, stateDir, scenarioFile };
  }

  test('never built through BuildProject: EnableConfig is not refused (known limit, Activate compiles)', async () => {
    const s = await serverWithoutSwitch('library-only');
    try {
      const r = await s.call('EnableConfig', { Force: true });
      assert.equal(r.error.code, 'FIXTURE_NO_RUNTIME', JSON.stringify(r.error));
      assert.equal(r.data.platformFixed, false);
    } finally {
      await s.client.close();
    }
  });

  test('LIBRARY_UNRESOLVED, then EnableConfig and PlcLogin refuse (also in a new bridge) until a complete build', async () => {
    const s = await serverWithoutSwitch('library-only');
    try {
      const b = await s.call('BuildProject');
      assert.equal(b.error.code, 'LIBRARY_UNRESOLVED');
      assert.match(b.data.buildRequired, /LIBRARY_UNRESOLVED, 7 unresolved library error\(s\)/);
      assert.ok(fs.existsSync(path.join(s.stateDir, 'build-required.json')), 'state is a file');

      const e = await s.call('EnableConfig', { Force: true });
      assert.equal(e.error.code, 'BUILD_REQUIRED', JSON.stringify(e.error));
      assert.match(e.error.message, /LIBRARY_UNRESOLVED/);
      assert.match(e.error.message, /did not prove that the PLC code was compiled/);
      assert.doesNotMatch(e.error.message, /previous platform/);
      assert.ok(!e.data.steps.some((st) => st.step === 'set-config'), 'nothing activated');
      assert.match(e.error.hint, /#56/);

      for (const LoginMode of ['Regular', 'Download', 'OnlineChange']) {
        const l = await s.call('PlcLogin', { LoginMode });
        assert.equal(l.error.code, 'BUILD_REQUIRED', `${LoginMode}: ${JSON.stringify(l.error)}`);
        assert.match(l.error.message, new RegExp(`Not logged in \\(LoginMode ${LoginMode}\\)`));
      }
      const sp = await s.call('SendPlcProgram');
      assert.equal(sp.error.code, 'BUILD_REQUIRED', JSON.stringify(sp.error));

      const other = await serverWithoutSwitch('library-only', { TCAUTO_STATE_DIR: s.stateDir });
      try {
        const again = await other.call('EnableConfig', { Force: true });
        assert.equal(again.error.code, 'BUILD_REQUIRED', 'survives a bridge restart');
      } finally {
        await other.client.close();
      }

      // #61: an accepted AllowUnresolvedLibrary build is not complete - EnableConfig / PlcLogin still refuse
      const acc = await s.call('BuildProject', { AllowUnresolvedLibrary: true });
      assert.equal(acc.success, true);
      assert.equal(acc.data.warningCode, 'LIBRARY_UNRESOLVED');
      assert.equal(acc.data.completeBuild, false);
      const ea = await s.call('EnableConfig', { Force: true });
      assert.equal(ea.error.code, 'BUILD_REQUIRED', JSON.stringify(ea.error));
      assert.ok(!ea.data.steps.some((st) => st.step === 'set-config'), 'nothing activated');
      const la = await s.call('PlcLogin', { LoginMode: 'Download' });
      assert.equal(la.error.code, 'BUILD_REQUIRED', JSON.stringify(la.error));

      fs.writeFileSync(s.scenarioFile, 'clean');
      const ok = await s.call('BuildProject');
      assert.equal(ok.success, true);
      assert.equal(ok.data.completeBuild, true);
      const after = await s.call('EnableConfig', { Force: true });
      assert.equal(after.error.code, 'FIXTURE_NO_RUNTIME', JSON.stringify(after.error));
      assert.ok(!fs.existsSync(path.join(s.stateDir, 'build-required.json')), 'state removed by the complete build');
    } finally {
      await s.client.close();
    }
  });

  // One server for the scenarios below (fewer powershell.exe next to the timing-sensitive
  // modal-probe / server tests): the scenario is switched through the file, and a 'clean' build
  // (complete) clears the entry before the next scenario.
  let shared56 = null;
  async function s56(scenario) {
    if (!shared56) {
      const s = await serverWithoutSwitch(scenario);
      const call = s.call;
      s.call = (name, args) =>
        dropOnThrow(
          () => call(name, args),
          () => {
            if (shared56 === s) shared56 = null;
            return s.client;
          }
        );
      shared56 = s;
    }
    fs.writeFileSync(shared56.scenarioFile, scenario);
    return shared56;
  }
  async function clearWithCleanBuild() {
    const s = await s56('clean');
    const ok = await s.call('BuildProject');
    assert.equal(ok.data.completeBuild, true, JSON.stringify(ok));
    assert.ok(!fs.existsSync(path.join(s.stateDir, 'build-required.json')), 'cleared by the complete build');
  }
  after(async () => {
    if (shared56) await shared56.client.close();
  });

  const unverified = {
    c0046: { why: /BUILD_FAILED/ },
    'no-lbi-library': { why: /LIBRARY_UNRESOLVED/ },
    'errorlist-unavailable': { why: /success with completeBuild=false, warningCodes=\[CODE_NOT_VERIFIED\]/ },
    skipped: { why: /success with completeBuild=false, warningCodes=\[PROJECT_SKIPPED_BY_CONFIGURATION, CODE_NOT_VERIFIED\]/ },
    // review S1: a build that was started but never finished is recorded as well
    'build-timeout': { args: { TimeoutSec: 5 }, code: 'BUILD_TIMEOUT', why: /\(BUILD_TIMEOUT\)/ },
    'build-modal': { args: { TimeoutSec: 60 }, code: 'IDE_MODAL_DIALOG', why: /IDE_MODAL_DIALOG during the build/ },
    'build-throws': { code: 'BUILD_FAILED', why: /BUILD_FAILED, exception during the build/ }
  };
  for (const scenario of Object.keys(unverified)) {
    test(`${scenario}: recorded, EnableConfig and PlcLogin refuse until a complete build`, async () => {
      const c = unverified[scenario];
      const s = await s56(scenario);
      const b = await s.call('BuildProject', c.args ?? {});
      if (c.code) assert.equal(b.error?.code, c.code, JSON.stringify(b));
      assert.match(b.data.buildRequired, c.why, JSON.stringify(b.data));
      const e = await s.call('EnableConfig', { Force: true });
      assert.equal(e.error.code, 'BUILD_REQUIRED', JSON.stringify(e.error));
      assert.match(e.error.message, c.why);
      const l = await s.call('PlcLogin', { LoginMode: 'Download' });
      assert.equal(l.error.code, 'BUILD_REQUIRED', JSON.stringify(l.error));
      await clearWithCleanBuild();
    });
  }

  test('solution without PLC project: a successful build records nothing', async () => {
    const s = await s56('no-plc');
    const b = await s.call('BuildProject');
    assert.equal(b.success, true);
    assert.equal(b.data.completeBuild, false);
    assert.equal(b.data.buildRequired, undefined);
    const e = await s.call('EnableConfig', { Force: true });
    assert.equal(e.error.code, 'FIXTURE_NO_RUNTIME', JSON.stringify(e.error));
  });

  // #65: a code change after the last complete build is remembered as well (kind code-changed),
  // so EnableConfig / PlcLogin do not let Activate / Login compile it unchecked.
  test('#65 WritePouCode after a complete build: EnableConfig and PlcLogin refuse (code-changed, also in a new bridge) until a complete build', async () => {
    const s = await serverWithoutSwitch('clean');
    const write = { PouName: 'MAIN', PouPath: 'TIPC^plc^plc Project^POUs^MAIN', Implementation: 'n := n + 1;' };
    try {
      const b = await s.call('BuildProject');
      assert.equal(b.data.completeBuild, true, JSON.stringify(b));
      const free = await s.call('EnableConfig', { Force: true });
      assert.equal(free.error.code, 'FIXTURE_NO_RUNTIME', 'not refused right after a complete build');

      const w = await s.call('WritePouCode', write);
      assert.equal(w.success, true, JSON.stringify(w));
      assert.deepEqual(w.data.updated, ['implementation']);
      // data.buildRequired / error.message name MCP tools too (phase2-3.8.md P1)
      assert.equal(w.data.buildRequired, 'PLC code changed by WritePouCode MAIN [implementation]');
      assert.equal(w.data.stateWarning, undefined);
      assert.ok(fs.existsSync(path.join(s.stateDir, 'build-required.json')), 'state is a file');

      const e = await s.call('EnableConfig', { Force: true });
      assert.equal(e.error.code, 'BUILD_REQUIRED', JSON.stringify(e.error));
      assert.match(e.error.message, /PLC code changed by WritePouCode MAIN \[implementation\]/);
      assert.match(e.error.message, /changed after the last complete build.*#65/);
      // hints reach the client with MCP tool names (Write-TcPouCode -> WritePouCode, lib/tools.js)
      assert.match(e.error.hint, /^Recorded: code-changed \(PLC code changed by WritePouCode MAIN \[implementation\]\)\. Run BuildProject until data\.completeBuild = true/);
      assert.ok(!e.data.steps.some((st) => st.step === 'set-config'), 'nothing activated');
      for (const LoginMode of ['Regular', 'Download', 'OnlineChange']) {
        const l = await s.call('PlcLogin', { LoginMode });
        assert.equal(l.error.code, 'BUILD_REQUIRED', `${LoginMode}: ${JSON.stringify(l.error)}`);
        assert.match(l.error.message, /PLC code changed by WritePouCode MAIN/);
        assert.match(l.error.hint, /code-changed/);
      }

      const other = await serverWithoutSwitch('clean', { TCAUTO_STATE_DIR: s.stateDir });
      try {
        const again = await other.call('PlcLogin', { LoginMode: 'Download' });
        assert.equal(again.error.code, 'BUILD_REQUIRED', 'survives a bridge restart');
        assert.match(again.error.message, /WritePouCode MAIN/);
      } finally {
        await other.client.close();
      }

      // a build that is not complete keeps the change and adds unverified-build (kind order kept)
      fs.writeFileSync(s.scenarioFile, 'library-only');
      const lib = await s.call('BuildProject');
      assert.equal(lib.error.code, 'LIBRARY_UNRESOLVED');
      const both = await s.call('EnableConfig', { Force: true });
      assert.equal(both.error.code, 'BUILD_REQUIRED');
      assert.match(both.error.message, /LIBRARY_UNRESOLVED.*; and PLC code changed by WritePouCode MAIN/);
      assert.match(both.error.hint, /^Recorded: unverified-build \(.*\); code-changed \(/);

      fs.writeFileSync(s.scenarioFile, 'clean');
      const ok = await s.call('BuildProject');
      assert.equal(ok.data.completeBuild, true, JSON.stringify(ok));
      const after = await s.call('EnableConfig', { Force: true });
      assert.equal(after.error.code, 'FIXTURE_NO_RUNTIME', JSON.stringify(after.error));
      assert.ok(!fs.existsSync(path.join(s.stateDir, 'build-required.json')), 'state removed by the complete build');
    } finally {
      await s.client.close();
    }
  });

  test('#65 WritePouCode that writes nothing (INVALID_PARAMS / not found) records nothing', async () => {
    const s = await serverWithoutSwitch('clean');
    try {
      const nf = await s.call('WritePouCode', { PouName: 'NOPE', PouPath: 'TIPC^plc^plc Project^POUs^NOPE', Implementation: 'x := 1;' });
      assert.equal(nf.success, false, JSON.stringify(nf));
      assert.equal(nf.data?.buildRequired, undefined);
      assert.ok(!fs.existsSync(path.join(s.stateDir, 'build-required.json')), 'nothing recorded');
      const e = await s.call('EnableConfig', { Force: true });
      assert.equal(e.error.code, 'FIXTURE_NO_RUNTIME', JSON.stringify(e.error));
    } finally {
      await s.client.close();
    }
  });

  // PR #44 review nit: data.warning / data.stateWarning end to end when the state cannot be written
  test('state directory not writable: warnings reach the MCP client, the entry still blocks in that bridge', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'tcauto-ro-'));
    stateDirs.push(dir);
    const blocker = path.join(dir, 'a-file');
    fs.writeFileSync(blocker, 'not a directory');
    const unwritable = path.join(blocker, 'state'); // a directory below a file cannot be created

    // a. platform switch (fixture default RT -> target OS): EnableConfig data.warning
    const a = await startServer('library-only', { TCAUTO_STATE_DIR: unwritable });
    try {
      const r = bodyOf(await a.callTool({ name: 'EnableConfig', arguments: { Force: true } }));
      assert.equal(r.error.code, 'LIBRARY_UNRESOLVED', JSON.stringify(r.error));
      assert.match(r.data.warning, /BUILD_REQUIRED was recorded in this process only/);
      const again = bodyOf(await a.callTool({ name: 'EnableConfig', arguments: { Force: true } }));
      assert.equal(again.error.code, 'BUILD_REQUIRED', 'in-memory entry still enforced');
    } finally {
      await a.close();
    }

    // b. unverified build without switch: BuildProject data.stateWarning, PlcLogin refused in that bridge
    const b = await serverWithoutSwitch('library-only', { TCAUTO_STATE_DIR: unwritable });
    try {
      const r = await b.call('BuildProject');
      assert.equal(r.error.code, 'LIBRARY_UNRESOLVED');
      assert.match(r.data.stateWarning, /BUILD_REQUIRED was recorded in this process only/);
      const l = await b.call('PlcLogin', { LoginMode: 'Download' });
      assert.equal(l.error.code, 'BUILD_REQUIRED', JSON.stringify(l.error));
    } finally {
      await b.client.close();
    }

    // c. code change (#65): WritePouCode data.stateWarning, PlcLogin refused in that bridge
    const c = await serverWithoutSwitch('clean', { TCAUTO_STATE_DIR: unwritable });
    try {
      const w = await c.call('WritePouCode', { PouName: 'MAIN', PouPath: 'TIPC^plc^plc Project^POUs^MAIN', Implementation: 'n := 2;' });
      assert.equal(w.success, true, JSON.stringify(w));
      assert.match(w.data.buildRequired, /WritePouCode MAIN/);
      assert.match(w.data.stateWarning, /BUILD_REQUIRED was recorded in this process only/);
      const l = await c.call('PlcLogin', { LoginMode: 'Download' });
      assert.equal(l.error.code, 'BUILD_REQUIRED', JSON.stringify(l.error));
    } finally {
      await c.client.close();
    }
  });
});
