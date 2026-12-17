import { test, describe } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import { loadToolCatalog, validateParams, computeTimeoutMs, toToolResult, buildCmdletNameMap, rewriteHintCmdletNames, rewriteResultHints, MAX_CALL_TIMEOUT_MS, MIN_CALL_TIMEOUT_MS } from '../lib/tools.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const catalog = loadToolCatalog(path.join(__dirname, 'fixtures', 'tools.fixture.json'));

describe('loadToolCatalog', () => {
  test('returns a Map keyed by tool name', () => {
    assert.equal(catalog.size, 3);
    assert.equal(catalog.get('ConnectIde').cmdlet, 'Connect-TcIde');
    assert.equal(catalog.meta.moduleVersion, '0.1.0');
  });
});

describe('validateParams', () => {
  const connect = catalog.get('ConnectIde');
  const read = catalog.get('ReadVariable');

  test('accepts known params and drops null/undefined', () => {
    const r = validateParams(connect, { ProgId: 'X', SolutionPath: null, NoLaunch: undefined });
    assert.deepEqual(r, { ok: true, params: { ProgId: 'X' } });
  });

  test('accepts missing args object', () => {
    assert.deepEqual(validateParams(connect, undefined), { ok: true, params: {} });
  });

  test('rejects unknown params with allowed-list hint', () => {
    const r = validateParams(connect, { Bogus: 1 });
    assert.equal(r.ok, false);
    assert.equal(r.error.code, 'INVALID_PARAMS');
    assert.equal(r.error.message, "Unknown parameter 'Bogus' for ConnectIde");
    assert.match(r.error.hint, /Allowed: ProgId, SolutionPath, NoLaunch/);
  });

  test('rejects missing required', () => {
    const r = validateParams(read, {});
    assert.equal(r.ok, false);
    assert.equal(r.error.code, 'INVALID_PARAMS');
    assert.match(r.error.message, /Missing required parameter 'Path'/);
  });

  test('required satisfied by null is still missing', () => {
    const r = validateParams(read, { Path: null });
    assert.equal(r.ok, false);
    assert.match(r.error.message, /Missing required parameter 'Path'/);
  });

  test('checks enum', () => {
    assert.equal(validateParams(read, { Path: ['a'], Mode: 'Raw' }).ok, true);
    const r = validateParams(read, { Path: ['a'], Mode: 'Bogus' });
    assert.equal(r.ok, false);
    assert.match(r.error.message, /must be one of "Value", "Raw"/);
  });

  test('checks basic types', () => {
    assert.equal(validateParams(connect, { ProgId: 5 }).ok, false);
    assert.equal(validateParams(connect, { NoLaunch: 'yes' }).ok, false);
    assert.equal(validateParams(read, { Path: 'MAIN.x' }).ok, false, 'string is not an array');
    assert.equal(validateParams(read, { Path: [1] }).ok, false, 'array items must be strings');
    assert.equal(validateParams(read, { Path: [] }).ok, false, 'minItems 1');
    assert.equal(validateParams(read, { Path: ['a'], TimeoutMs: 1.5 }).ok, false, 'integer');
    assert.equal(validateParams(read, { Path: ['a'], TimeoutMs: 1500 }).ok, true);
  });

  test('{} schema accepts anything', () => {
    const tool = { name: 'T', inputSchema: { type: 'object', properties: { Any: {} } } };
    assert.equal(validateParams(tool, { Any: { nested: [1, 2] } }).ok, true);
    assert.equal(validateParams(tool, { Any: 'str' }).ok, true);
  });

  test('rejects non-object arguments', () => {
    assert.equal(validateParams(connect, 'nope').ok, false);
    assert.equal(validateParams(connect, [1]).ok, false);
  });

  test('checks minimum / maximum on integer and number', () => {
    assert.equal(validateParams(read, { Path: ['a'], TimeoutMs: 1 }).ok, true);
    assert.equal(validateParams(read, { Path: ['a'], TimeoutMs: 600000 }).ok, true);
    const low = validateParams(read, { Path: ['a'], TimeoutMs: 0 });
    assert.equal(low.ok, false);
    assert.equal(low.error.code, 'INVALID_PARAMS');
    assert.match(low.error.message, /TimeoutMs.*>= 1, got 0/);
    const high = validateParams(read, { Path: ['a'], TimeoutMs: 99999999 });
    assert.equal(high.ok, false);
    assert.match(high.error.message, /TimeoutMs.*<= 600000, got 99999999/);

    const tool = { name: 'T', inputSchema: { type: 'object', properties: { Ratio: { type: 'number', minimum: 0, maximum: 1 } } } };
    assert.equal(validateParams(tool, { Ratio: 0.5 }).ok, true);
    assert.equal(validateParams(tool, { Ratio: 1.5 }).ok, false);
    assert.equal(validateParams(tool, { Ratio: -0.1 }).ok, false);
  });

  test('object values: empty key or keys differing only in case -> INVALID_PARAMS (PS 5.1 ConvertFrom-Json)', () => {
    const tool = {
      name: 'T',
      inputSchema: {
        type: 'object',
        properties: { Values: { type: 'object' }, Any: {}, List: { type: 'array', items: { type: 'object' } } }
      }
    };
    assert.equal(validateParams(tool, { Values: { Name: 'x', Age: 1, nested: { Deep: [{ ok: true }] } } }).ok, true);

    const empty = validateParams(tool, { Values: { '': 1 } });
    assert.equal(empty.ok, false);
    assert.equal(empty.error.code, 'INVALID_PARAMS');
    assert.match(empty.error.message, /Parameter 'Values' of T contains an empty property name/);

    const dup = validateParams(tool, { Values: { Name: 'x', name: 'y' } });
    assert.equal(dup.ok, false);
    assert.match(dup.error.message, /properties 'Name' and 'name' that differ only in case/);

    const nested = validateParams(tool, { Any: { outer: { A: 1, a: 2 } } });
    assert.equal(nested.ok, false);
    assert.match(nested.error.message, /Parameter 'Any' of T\.outer contains properties 'A' and 'a'/);

    const inArray = validateParams(tool, { List: [{ ok: 1 }, { '': 2 }] });
    assert.equal(inArray.ok, false);
    assert.match(inArray.error.message, /Parameter 'List' of T\[1\] contains an empty property name/);

    const deepArray = validateParams(tool, { Any: [[{ X: 1, x: 2 }]] });
    assert.equal(deepArray.ok, false);
  });
});

describe('computeTimeoutMs', () => {
  // #354: what EnableConfig does outside TimeoutSec / ActivateTimeoutSec (platform switch + rebuild, checks, diagnostics): 1115 s
  test('#354 EnableConfig: the larger of TimeoutSec / ActivateTimeoutSec + 1115 s', () => {
    const t = { name: 'EnableConfig', timeoutMs: 1415000 };
    assert.equal(computeTimeoutMs(t, {}), 1415000);
    assert.equal(computeTimeoutMs(t, { TimeoutSec: 120 }), 1415000);
    assert.equal(computeTimeoutMs(t, { TimeoutSec: 900 }), 2015000);
    assert.equal(computeTimeoutMs(t, { ActivateTimeoutSec: 3600 }), 4715000, 'without Force Activate is bounded by ActivateTimeoutSec only');
    assert.equal(computeTimeoutMs(t, { Force: true, TimeoutSec: 900, ActivateTimeoutSec: 600 }), 2015000);
    assert.equal(computeTimeoutMs({ name: 'Other', timeoutMs: 120000 }, { ActivateTimeoutSec: 3600 }), 120000);
  });
  // #354: the test cases of RunTestCycle come on top of the fixed steps: wait + 10 s per read / write
  test('#354 RunTestCycle: timeoutMs + wait and reads / writes of every test case', () => {
    const t = { name: 'RunTestCycle', timeoutMs: 2850000 };
    const a = [{ Path: 'MAIN.n', Expected: 1 }];
    assert.equal(computeTimeoutMs(t, { TestCases: [] }), 2850000);
    assert.equal(computeTimeoutMs(t, { TestCases: [{ waitUntil: [{ Path: 'x' }], waitTimeoutMs: 600000, assertions: a }] }), 2850000 + 600000 + 20000);
    assert.equal(computeTimeoutMs(t, { TestCases: [{ waitUntil: { Path: 'x' }, assertions: a }] }), 2850000 + 5000 + 20000, 'default waitTimeoutMs 5000, one condition');
    assert.equal(computeTimeoutMs(t, { TestCases: [{ waitMs: 1000, setup: a, teardown: a, assertions: a }, { WaitMs: 2000, Assertions: a }] }), 2850000 + 1000 + 30000 + 2000 + 10000);
    assert.equal(computeTimeoutMs(t, { TestCases: [null, { waitMs: 'x' }, { waitMs: -5 }] }), 2850000);
    assert.equal(computeTimeoutMs(t, { TestCases: Array(20).fill({ waitUntil: a, waitTimeoutMs: 600000 }) }), MAX_CALL_TIMEOUT_MS);
  });
  test('BuildProject gets a 310 s grace after TimeoutSec (Error List read after the build #107 / #138, pre-build modal gate #352)', () => {
    assert.equal(computeTimeoutMs({ name: 'BuildProject', timeoutMs: 910000 }, { TimeoutSec: 900 }), 1210000);
    assert.equal(computeTimeoutMs({ name: 'BuildProject', timeoutMs: 910000 }, {}), 910000);
    assert.equal(computeTimeoutMs({ name: 'CleanProject', timeoutMs: 120000 }, { TimeoutSec: 300 }), 360000);
    assert.equal(computeTimeoutMs({ name: 'ConnectIde', timeoutMs: 120000 }, { TimeoutSec: 300 }), 330000);
  });
  test('uses tool.timeoutMs (or 120000 default) when no timing args', () => {
    assert.equal(computeTimeoutMs({ timeoutMs: 2000 }, {}), 2000);
    assert.equal(computeTimeoutMs({}, {}), 120000);
    assert.equal(computeTimeoutMs({ timeoutMs: 600000 }), 600000);
  });

  test('TimeoutSec*1000 + 30000 wins when larger', () => {
    assert.equal(computeTimeoutMs({ timeoutMs: 120000 }, { TimeoutSec: 300 }), 330000);
    assert.equal(computeTimeoutMs({ timeoutMs: 600000 }, { TimeoutSec: 10 }), 600000);
  });

  test('TimeoutMs + DurationMs + 30000 wins when larger', () => {
    assert.equal(computeTimeoutMs({ timeoutMs: 120000 }, { TimeoutMs: 100000, DurationMs: 50000 }), 180000);
    assert.equal(computeTimeoutMs({ timeoutMs: 120000 }, { DurationMs: 100000 }), 130000);
    assert.equal(computeTimeoutMs({ timeoutMs: 120000 }, { TimeoutMs: 5000 }), 120000);
  });

  test('UntilTimeoutMs counts like TimeoutMs', () => {
    assert.equal(computeTimeoutMs({ timeoutMs: 120000 }, { UntilTimeoutMs: 200000 }), 230000);
    assert.equal(computeTimeoutMs({ timeoutMs: 120000 }, { TimeoutMs: 100000, UntilTimeoutMs: 50000, DurationMs: 10000 }), 190000);
  });

  test('result is clamped to [1 s, 2 h] so setTimeout never overflows', () => {
    assert.equal(MIN_CALL_TIMEOUT_MS, 1000);
    assert.equal(MAX_CALL_TIMEOUT_MS, 7_200_000);
    assert.equal(computeTimeoutMs({ timeoutMs: 120000 }, { TimeoutSec: 99999999 }), MAX_CALL_TIMEOUT_MS);
    assert.equal(computeTimeoutMs({ timeoutMs: 120000 }, { TimeoutMs: Number.MAX_SAFE_INTEGER }), MAX_CALL_TIMEOUT_MS);
    assert.equal(computeTimeoutMs({ timeoutMs: 120000 }, { TimeoutSec: Infinity }), 120000, 'non-finite values are ignored (cannot come from JSON)');
    assert.equal(computeTimeoutMs({ timeoutMs: 10 }, {}), MIN_CALL_TIMEOUT_MS);
    assert.equal(computeTimeoutMs({ timeoutMs: 7_200_000 }, { TimeoutSec: 7200 }), MAX_CALL_TIMEOUT_MS);
    assert.equal(computeTimeoutMs({ timeoutMs: 600000 }, { TimeoutSec: 3600 }), 3630000, 'inside the range: untouched');
  });
});

describe('toToolResult', () => {
  test('success result is not an error and carries structuredContent', () => {
    const r = toToolResult({ success: true, data: { a: 1 } });
    assert.equal(r.isError, false);
    assert.deepEqual(r.structuredContent, { success: true, data: { a: 1 } });
    assert.equal(r.content[0].type, 'text');
    assert.deepEqual(JSON.parse(r.content[0].text), { success: true, data: { a: 1 } });
  });

  test('failure result is an error', () => {
    const r = toToolResult({ success: false, error: { code: 'X', message: 'm' } });
    assert.equal(r.isError, true);
    assert.match(r.content[0].text, /"code": "X"/);
  });
});

describe('cmdlet name rewriting in hints', () => {
  const names = buildCmdletNameMap(catalog, {
    'Enter-TcPlcOnline': 'PlcLogin',
    'Reset-TcSolution': 'ResetSolution',
    'Connect-TcAds': 'ConnectAds',
    'Set-TcPlcState': 'SetPlcState',
    'Enable-TcConfig': 'EnableConfig',
    'Disconnect-TcIde': 'DisconnectIde',
    'Get-TcIdeModalDialog': 'GetIdeModalDialog',
    'Set-TcTarget': 'SetTarget'
  });
  const rw = (s) => rewriteHintCmdletNames(s, names);

  test('loadToolCatalog builds byCmdlet', () => {
    assert.equal(catalog.byCmdlet.get('Connect-TcIde'), 'ConnectIde');
    assert.equal(names.get('Connect-TcIde'), 'ConnectIde');
    assert.equal(names.get('Get-TcIdeModalDialog'), 'GetIdeModalDialog');
  });

  test('plain names, parameters and unknown cmdlets', () => {
    assert.equal(rw('Enter-TcPlcOnline'), 'PlcLogin');
    assert.equal(rw('Reset-TcSolution'), 'ResetSolution');
    assert.equal(rw('呼叫 Connect-TcAds'), '呼叫 ConnectAds');
    assert.equal(rw('Connect-TcIde -SolutionPath <sln>'), 'ConnectIde SolutionPath=<sln>');
    assert.equal(rw('Set-TcPlcState -State Run'), 'SetPlcState State=Run');
    assert.equal(rw('Enable-TcConfig -Force'), 'EnableConfig Force=true');
    assert.equal(rw('Disconnect-TcIde -Quit(或 kill IDE)'), 'DisconnectIde Quit=true(或 kill IDE)');
    assert.equal(rw('Foo-TcBar -X 1'), 'Foo-TcBar -X 1');
  });

  test('quoted parameter values stay whole (ACTIVATE_FAILED hint)', () => {
    assert.equal(
      rw("執行 Set-TcTarget -AmsNetId 199.5.42.250.1.1 -Platform 'TwinCAT OS (x64)'(Usermode Runtime / UmRT),再重跑 Build-TcProject"),
      "執行 SetTarget AmsNetId=199.5.42.250.1.1 Platform='TwinCAT OS (x64)'(Usermode Runtime / UmRT),再重跑 BuildProject"
    );
    assert.equal(rw('Set-TcTarget -Platform "TwinCAT RT (x64)" -Configuration Release'), 'SetTarget Platform="TwinCAT RT (x64)" Configuration=Release');
  });

  // PR #54 (bfs2021), fixture catalog: a switch does not swallow the word after it (#53)
  test('a switch does not swallow the word after it (#53)', () => {
    assert.equal(
      rw('Build-TcProject -AllowUnresolvedLibrary if the user accepts'),
      'BuildProject AllowUnresolvedLibrary=true if the user accepts'
    );
    assert.equal(
      rw('Build-TcProject -AllowUnresolvedLibrary / Enable-TcConfig -Version 1.0'),
      'BuildProject AllowUnresolvedLibrary=true / EnableConfig Version=1.0'
    );
    assert.equal(
      rw('Build-TcProject -Hang 需要使用者同意後繼續'),
      'BuildProject Hang=true 需要使用者同意後繼續'
    );
  });

  test('a parameter with a value still consumes it', () => {
    assert.equal(
      rw('Connect-TcIde -SolutionPath MySln.sln -NoLaunch'),
      'ConnectIde SolutionPath=MySln.sln NoLaunch=true'
    );
    assert.equal(rw('Read-TcVariable -Path PLC1.MAIN.x -Mode Raw'), 'ReadVariable Path=PLC1.MAIN.x Mode=Raw');
  });

  test('real mixed Chinese sentence', () => {
    assert.equal(
      rw('PLC runtime port 851 不存在:程式尚未下載或 PLC 未啟動。先 Enter-TcPlcOnline,再 Set-TcPlcState -State Run'),
      'PLC runtime port 851 不存在:程式尚未下載或 PLC 未啟動。先 PlcLogin,再 SetPlcState State=Run'
    );
  });

  // Tree tool hints name the cmdlet only; the rewrite turns it into the tool name (phase1-2.8.md #5:
  // "LookupTreeItem (Get-TcTreeItem)" used to become "LookupTreeItem (LookupTreeItem)").
  test('tree tool hints: cmdlet names become tool names, nothing doubled', () => {
    // the real tools.json: these cmdlets are not all in the fixture
    const real = buildCmdletNameMap(loadToolCatalog(path.join(__dirname, '..', 'tools.json')));
    const rw = (s) => rewriteHintCmdletNames(s, real);
    assert.equal(
      rw("'TIRT^NoSuchTask' not found: nearest existing parent is 'TIRT'. Use Get-TcTreeItem -Path 'TIRT' to browse."),
      "'TIRT^NoSuchTask' not found: nearest existing parent is 'TIRT'. Use LookupTreeItem Path='TIRT' to browse."
    );
    assert.equal(rw('Use Get-TcTreeItem on one of them, or Get-TcProjectTree.'), 'Use LookupTreeItem on one of them, or GetProjectTree.');
    assert.equal(rw('先用 Get-TcTreeItem 或 Get-TcProjectTree 查到確切路徑再重試'), '先用 LookupTreeItem 或 GetProjectTree 查到確切路徑再重試');
    assert.equal(rw('先 Exit-TcPlcOnline,再重跑同一個 tool'), '先 PlcLogout,再重跑同一個 tool');
    assert.equal(
      rw("rerun Export-TcTreeItem -Path 'TIPC^Plc^Plc Project^POUs' -FilePath 'C:\\Temp\\My Export\\POUs.zip'. Import it again with Import-TcTreeItem (the .zip file)."),
      "rerun ExportChild Path='TIPC^Plc^Plc Project^POUs' FilePath='C:\\Temp\\My Export\\POUs.zip'. Import it again with ImportChild (the .zip file)."
    );
    assert.doesNotMatch(rw('Use Get-TcTreeItem -Path \'TIRT\''), /LookupTreeItem \(LookupTreeItem\)/);
  });

  // phase2-3.8.md P1: every row of the table, with the real tools.json (switch vs value parameters).
  describe('phase2-3.8 P1 rows (real tools.json)', () => {
    const catalogReal = loadToolCatalog(path.join(__dirname, '..', 'tools.json'));
    const real = buildCmdletNameMap(catalogReal, { 'Get-TcIdeModalDialog': 'GetIdeModalDialog' });
    const rw = (s) => rewriteHintCmdletNames(s, real);

    test('AddPouMember parent-kind: a switch does not swallow the next word; a lone -ParentPath', () => {
      assert.equal(
        rw('Look the parent up with Get-TcProjectTree -PlcOnly and pass its path as -ParentPath.'),
        'Look the parent up with GetProjectTree PlcOnly=true and pass its path as ParentPath.'
      );
    });

    test('TASK_CREATE_FAILED: -DryRun $false and the -AllowNoExport switch after it', () => {
      assert.equal(
        rw('都用 Remove-TcTreeItem -Path <path> -ConfirmName <Name> -DryRun $false -AllowNoExport,再重跑 Add-TcPlcTask'),
        '都用 DeleteChild Path=<path> ConfirmName=<Name> DryRun=false AllowNoExport=true,再重跑 AddPlcTask'
      );
    });

    // #321: the MODAL_SCAN_INCOMPLETE suffix of ExportChild / DeleteChild names the tool and its parameter
    test('#321 MODAL_SCAN_INCOMPLETE_TREEITEM: -ModalScanTimeoutSec <n> and the cmdlet become tool syntax', () => {
      assert.equal(
        rw('這次的掃描上限是 -ModalScanTimeoutSec 30:用同樣參數加 -ModalScanTimeoutSec 60(上限)重跑 Export-TcTreeItem;reason'),
        '這次的掃描上限是 ModalScanTimeoutSec=30:用同樣參數加 ModalScanTimeoutSec=60(上限)重跑 ExportChild;reason'
      );
      assert.equal(rw('先等機器負載降下來再重跑 Remove-TcTreeItem。'), '先等機器負載降下來再重跑 DeleteChild。');
    });

    // #321: computeTimeoutMs only reads TimeoutSec; the tools.json budget (worst case at
    // ModalScanTimeoutSec=60: 1 / 2 gates x (60 s prepare + 60 s scan) + 60 s) is never lowered
    test('#321 ExportChild / DeleteChild keep their tools.json timeout for any ModalScanTimeoutSec', () => {
      for (const [name, gates] of [['ExportChild', 1], ['DeleteChild', 2]]) {
        const t = catalogReal.get(name);
        const need = gates * (60 + t.inputSchema.properties.ModalScanTimeoutSec.maximum) * 1000 + 60000;
        assert.ok(t.timeoutMs >= need, `${name} timeoutMs ${t.timeoutMs} < ${need}`);
        assert.equal(computeTimeoutMs(t, { ModalScanTimeoutSec: 60 }), t.timeoutMs);
        assert.equal(computeTimeoutMs(t, {}), t.timeoutMs);
      }
    });

    // #354: timeouts cover the default budgets of the module (read from its source)
    test('#354 EnableConfig / RunTestCycle / Add* timeoutMs cover the module budgets', () => {
      const pub = path.join(__dirname, '..', '..', 'src', 'TwinCATAutomation', 'Public');
      const enable = fs.readFileSync(path.join(pub, 'Enable-TcConfig.ps1'), 'utf8');
      const def = Number(/\[int\]\$TimeoutSec = (\d+)/.exec(enable)?.[1]);
      const e = catalogReal.get('EnableConfig');
      assert.equal(def, 300);
      assert.equal(e.inputSchema.properties.TimeoutSec.default, def);
      assert.equal(e.timeoutMs, computeTimeoutMs({ name: 'EnableConfig', timeoutMs: 1000 }, { TimeoutSec: def }));
      // every limit below is read from the module source, so a changed step limit fails here
      const root = path.join(pub, '..');
      const pick = (file, re) => {
        const v = Number(re.exec(fs.readFileSync(path.join(root, file), 'utf8'))?.[1]);
        assert.ok(Number.isFinite(v) && v > 0, `${re} not found in ${file}`);
        return v;
      };
      const build = 'Public/Build-TcProject.ps1';
      const el = 'Private/Get-TcErrorListCom.ps1';
      const scan = 5 + 60 + pick(build, /\[int\]\$ModalScanTimeoutSec = (\d+)/) + 5; // cold bridge: 5 s + 60 s prepare, retry + 5 s prepare
      const buildSec = scan
        + pick(build, /-OperationName 'SolutionBuild\.Build' -TimeoutSec (\d+)/)
        + pick(build, /\[int\]\$TimeoutSec = (\d+)/)
        + pick(el, /\$script:TcErrorListSettleMaxMs = (\d+)/) / 1000
        + pick(el, /\$script:TcBuildErrorListReadTimeoutSec = (\d+)/);
      assert.equal(buildSec, 895);
      // BuildProject itself: the same sum + 15 s for the readbacks (#345)
      assert.equal(catalogReal.get('BuildProject').timeoutMs, (buildSec + 15) * 1000);
      assert.equal(computeTimeoutMs({ name: 'BuildProject', timeoutMs: 1000 }, { TimeoutSec: 600 }), (buildSec + 15) * 1000);
      // EnableConfig: rebuild after the platform switch + the scan before Activate without Force + 90 s margin
      assert.equal(e.timeoutMs, (def + buildSec + scan + 90) * 1000);
      // RunTestCycle: Build + EnableConfig + login + port 851 + PLC Run (set, wait) + PLC Stop + 120 s margin
      const cycle = 'Public/Invoke-TcTestCycle.ps1';
      const setState = pick('Public/Set-TcPlcState.ps1', /\[int\]\$TimeoutSec = (\d+)/);
      const login = pick(cycle, /\$loginBudgetSec = (\d+)/);
      const fixed = buildSec + e.timeoutMs / 1000 + login
        + pick(cycle, /\$waitPort = .* -TargetState Any -TimeoutSec (\d+)/) + setState
        + pick(cycle, /\$waitRun = .* -TargetState Run -TimeoutSec (\d+)/) + setState + 120;
      const cyc = catalogReal.get('RunTestCycle');
      assert.equal(cyc.timeoutMs, fixed * 1000);
      assert.match(cyc.description, new RegExp(`timeout ${fixed} s`));
      const src = fs.readFileSync(path.join(__dirname, '..', '..', 'src', 'TwinCATAutomation', 'Private', 'New-TcPlcObject.ps1'), 'utf8');
      const deadline = Number(/\$script:TcPlcObjectCallDeadlineSec\s*=\s*(\d+)/.exec(src)?.[1]);
      for (const name of ['AddPou', 'AddDut', 'AddGvl', 'AddInterface', 'AddPouMember']) {
        const t = catalogReal.get(name);
        assert.deepEqual([t.inputSchema.properties.ModalScanTimeoutSec.minimum, t.inputSchema.properties.ModalScanTimeoutSec.maximum], [1, 60], name);
        assert.equal(t.timeoutMs, (deadline + 60 + 30) * 1000, name); // + Project.Save 60 s + margin 30 s
      }
      assert.deepEqual([e.inputSchema.properties.ModalScanTimeoutSec.minimum, e.inputSchema.properties.ModalScanTimeoutSec.maximum], [1, 60]);
    });

    // #354: a client timeout copied from the docs must not be shorter than the longest tool timeout
    test('#354 MCP_TOOL_TIMEOUT / SDK timeout examples are longer than every tool timeout', () => {
      const root = path.join(__dirname, '..', '..');
      const longest = Math.max(...[...catalogReal.values()].map((t) => t.timeoutMs ?? 0));
      for (const [file, count] of [['README.md', 2], ['README.zh-TW.md', 2], ['docs/setup-mcp.md', 2], ['mcp-server/README.md', 2]]) {
        const lines = fs.readFileSync(path.join(root, file), 'utf8').split('\n').filter((l) => /MCP_TOOL_TIMEOUT|resetTimeoutOnProgress: true, timeout/.test(l));
        const values = lines.flatMap((l) => [...l.matchAll(/\b(\d{6,})\b/g)].map((m) => Number(m[1])));
        assert.ok(values.length >= count, `${file}: ${values.length} examples found`);
        for (const v of values) assert.ok(v > longest, `${file}: example ${v} ms <= ${longest} ms`);
      }
    });

    // #321 review M1: the module stops starting dialog scans and COM calls at its own call deadline
    // ($script:TcTreeItemCallDeadlineSec, TreeItemPath.ps1); the bridge kill (timeoutMs) comes 35 s later
    // ($script:TcTreeItemAfterDeadlineSec); no COM call (retries and the readback included) starts after the module
    // deadline, so a refusal there always reaches the caller before BRIDGE_TIMEOUT (review r2).
    test('#321 review M1: timeoutMs = module call deadline + reserve (read from the module source)', () => {
      const src = fs.readFileSync(path.join(__dirname, '..', '..', 'src', 'TwinCATAutomation', 'Private', 'TreeItem', 'TreeItemPath.ps1'), 'utf8');
      const reserve = Number(/\$script:TcTreeItemAfterDeadlineSec\s*=\s*(\d+)/.exec(src)?.[1]);
      assert.equal(reserve, 35);
      for (const [name, cmdlet] of [['ExportChild', 'Export-TcTreeItem'], ['DeleteChild', 'Remove-TcTreeItem']]) {
        const m = new RegExp(`'${cmdlet}'\\s*=\\s*(\\d+)`).exec(src);
        assert.ok(m, `${cmdlet} deadline not found in TreeItemPath.ps1`);
        assert.equal(catalogReal.get(name).timeoutMs, (Number(m[1]) + reserve) * 1000, name);
      }
    });

    test('TASK_NOT_FOUND / TASK_PROGRAM_ALREADY_LINKED: -DryRun $false and -DryRun:$false', () => {
      assert.equal(
        rw('用 data.plcTasks 裡的名稱當 -PlcTask 重跑;要新的 task 先 Add-TcPlcTask -Name <Name> -CycleTimeUs <us> -DryRun $false'),
        '用 data.plcTasks 裡的名稱當 PlcTask 重跑;要新的 task 先 AddPlcTask Name=<Name> CycleTimeUs=<us> DryRun=false'
      );
      assert.equal(
        rw('先 Remove-TcTaskProgram -ProgramName <data.existingLink> -PlcTask <舊 task> -DryRun $false,再 Add-TcTaskProgram -ProgramName <data.existingLink>'),
        '先 UnlinkProgramFromTask ProgramName=<data.existingLink> PlcTask=<舊 task> DryRun=false,再 LinkProgramToTask ProgramName=<data.existingLink>'
      );
      assert.equal(rw('Add-TcPlcTask -Name FastTask -DryRun:$false'), 'AddPlcTask Name=FastTask DryRun=false');
      assert.equal(rw('先 -DryRun $true 看預告'), '先 DryRun=true 看預告');
    });

    test('POU_CREATE_FAILED: a value parameter given without a value never becomes =true', () => {
      assert.equal(
        rw('用 Get-TcProjectTree -PlcOnly 找 <Plc> Project^POUs 的 path,當 -PlcProjectPath <path> 重跑同一個 tool;'),
        '用 GetProjectTree PlcOnly=true 找 <Plc> Project^POUs 的 path,當 PlcProjectPath=<path> 重跑同一個 tool;'
      );
      assert.equal(rw('後給 Add-TcPou -PlcProjectPath;0x98510001'), '後給 AddPou PlcProjectPath=<PlcProjectPath>;0x98510001');
      assert.doesNotMatch(rw('後給 Add-TcPou -PlcProjectPath;'), /PlcProjectPath=true/);
    });

    test('messages: AddInterface exists, UninstallLibrary wildcard', () => {
      assert.equal(
        rw("exists: an object named 'I_A' already exists at 'TIPC^P^P Project^POUs^I_A'. Pick another name, or change it with Write-TcPouCode -PouPath 'TIPC^P^P Project^POUs^I_A'."),
        "exists: an object named 'I_A' already exists at 'TIPC^P^P Project^POUs^I_A'. Pick another name, or change it with WritePouCode PouPath='TIPC^P^P Project^POUs^I_A'."
      );
      assert.equal(
        rw("-Version '3.*' contains a wildcard; Uninstall-TcLibrary removes exactly one installed version. Nothing was uninstalled."),
        "Version='3.*' contains a wildcard; UninstallLibrary removes exactly one installed version. Nothing was uninstalled."
      );
    });

    test('AddPlcTask verifyHint, UnlinkProgramFromTask warning, ImportPlcOpen restore / how, buildRequired', () => {
      assert.equal(
        rw("After Enable-TcConfig -Force, find n with Read-TcVariable -Path 'TwinCAT_SystemInfoVarList._TaskInfo[n].TaskName' (n = task index)"),
        "After EnableConfig Force=true, find n with ReadVariable Path=[\"TwinCAT_SystemInfoVarList._TaskInfo[n].TaskName\"] (n = task index)"
      );
      assert.equal(
        rw("copy it back over 'C:\\S\\P38Task.TcTTO', then Reset-TcSolution."),
        "copy it back over 'C:\\S\\P38Task.TcTTO', then ResetSolution."
      );
      assert.equal(
        rw("Import-TcPlcOpen -FilePath 'C:\\S\\.tcauto-backup\\x.xml' -Option Replace -DryRun $false"),
        "ImportPlcOpen FilePath='C:\\S\\.tcauto-backup\\x.xml' Option=Replace DryRun=false"
      );
      assert.equal(
        rw("after the XML restore, copy 'a' over 'b' and run Reset-TcSolution (not measured); or Import-TcTreeItem of 'c.zip' (not measured)"),
        "after the XML restore, copy 'a' over 'b' and run ResetSolution (not measured); or ImportChild of 'c.zip' (not measured)"
      );
      assert.equal(rw('PLC code changed by Add-TcInterface I_P38Base'), 'PLC code changed by AddInterface I_P38Base');
    });

    // #53 / PR #54: a switch (boolean in inputSchema) never swallows the word after it.
    test('#53: switch followed by prose, "/", CJK, a value parameter, a sentence end or the end', () => {
      // the issue text
      assert.equal(
        rw('Build-TcProject -AllowUnresolvedLibrary if the user accepts'),
        'BuildProject AllowUnresolvedLibrary=true if the user accepts'
      );
      assert.equal(
        rw('Build-TcProject -AllowUnresolvedLibrary / Enable-TcConfig -Force'),
        'BuildProject AllowUnresolvedLibrary=true / EnableConfig Force=true'
      );
      assert.equal(
        rw('請執行 Build-TcProject -AllowUnresolvedLibrary 需要使用者同意後繼續'),
        '請執行 BuildProject AllowUnresolvedLibrary=true 需要使用者同意後繼續'
      );
      // a value parameter after (or before) a switch still takes its value
      assert.equal(
        rw('Build-TcProject -AllowUnresolvedLibrary -ExpectedProject MyProj to build one project'),
        'BuildProject AllowUnresolvedLibrary=true ExpectedProject=MyProj to build one project'
      );
      assert.equal(
        rw('Build-TcProject -ExpectedProject MyProj -AllowUnresolvedLibrary and retry'),
        'BuildProject ExpectedProject=MyProj AllowUnresolvedLibrary=true and retry'
      );
      assert.equal(rw('Enable-TcConfig -Force -TimeoutSec 300'), 'EnableConfig Force=true TimeoutSec=300');
      // the switch at the end of the hint or of the sentence
      assert.equal(rw('Retry with Build-TcProject -AllowUnresolvedLibrary'), 'Retry with BuildProject AllowUnresolvedLibrary=true');
      assert.equal(rw('Retry with Build-TcProject -AllowUnresolvedLibrary.'), 'Retry with BuildProject AllowUnresolvedLibrary=true.');
      assert.equal(rw('請執行 Enable-TcConfig -Force'), '請執行 EnableConfig Force=true');
    });

    test('lone PowerShell parameters, arrays, enums; switches of the named tool', () => {
      assert.equal(
        rw("invalid-selection = -Selection 每個元素一個物件(-Selection 'POUs.FB_A','DUTs.ST_B'),不要用 ^"),
        "invalid-selection = Selection 每個元素一個物件(Selection=[\"POUs.FB_A\",\"DUTs.ST_B\"]),不要用 ^"
      );
      assert.equal(rw("Export-TcPlcOpen -Selection 'POUs.FB_A' -FilePath <x>"), "ExportPlcOpen Selection=[\"POUs.FB_A\"] FilePath=<x>");
      assert.equal(rw('換一個 -Name;給 -ReturnType,或拿掉 -Access / -Language'), '換一個 Name;給 ReturnType,或拿掉 Access / Language');
      assert.equal(rw('不需要覆蓋就改用 -Option Rename'), '不需要覆蓋就改用 Option=Rename');
      assert.equal(rw('換一個 -FilePath,或加 -Overwrite 重跑 Save-TcArchive'), '換一個 FilePath,或加 Overwrite=true 重跑 SaveArchive');
      assert.equal(rw("Extends: -Extends 'I_Base'"), "Extends: Extends='I_Base'");
      assert.equal(rw('Get-TcLibraries -Repository 確認'), 'GetLibraries Repository=true 確認');
      assert.equal(rw('-Kind Library'), 'Kind=Library');
      // not a known parameter, inside a word, or a number: untouched
      assert.equal(rw('-NoSuchParam x; a-Name; -1'), '-NoSuchParam x; a-Name; -1');
    });

    // retest N1 / N3
    test('retest N1: a parameter after a CJK full stop or before CJK text is rewritten', () => {
      assert.equal(
        rw('剛 Activate / 重啟後可重試一次。-PlcProjectPath 可給 PLC 名稱(FrameworkUnitTest)或樹路徑'),
        '剛 Activate / 重啟後可重試一次。PlcProjectPath 可給 PLC 名稱(FrameworkUnitTest)或樹路徑'
      );
      assert.equal(rw('用 -PouPath。-PouName 也可以'), '用 PouPath。PouName 也可以');
      assert.equal(rw('加 -Overwrite重跑'), '加 Overwrite=true重跑');
    });

    test('retest N3: identifier values in prose, JSON arrays, no doubled tool names', () => {
      assert.equal(
        rw('Pass the name of the interface to extend, e.g. -Extends I_Base, or leave -Extends out.'),
        'Pass the name of the interface to extend, e.g. Extends=I_Base, or leave Extends out.'
      );
      // ReadVariable Path IS an array parameter ("Always an array, also for a single variable", tools.json;
      // validateParams refuses a string): written as a JSON array
      assert.equal(rw("Read-TcVariable -Path 'MAIN.n'"), 'ReadVariable Path=["MAIN.n"]');
      assert.equal(validateParams(catalogReal.get('ReadVariable'), { Path: ['MAIN.n'] }).ok, true);
      assert.equal(validateParams(catalogReal.get('ReadVariable'), { Path: 'MAIN.n' }).ok, false);
      // a string parameter keeps the quoted string
      assert.equal(rw("Get-TcTreeItem -Path 'TIRT'"), "LookupTreeItem Path='TIRT'");
    });

    // retest N1: every hint of the module, rewritten, keeps no PowerShell parameter and no doubled name
    test('sweep: all module hints rewrite cleanly', () => {
      const src = path.join(__dirname, '..', '..', 'src', 'TwinCATAutomation');
      const texts = [];
      const table = fs.readFileSync(path.join(src, 'Private', 'ConvertTo-TcAdsErrorCode.ps1'), 'utf8');
      for (const m of table.matchAll(/(?:\$script:TcErrorHints\['[A-Z_]+'\]|'[A-Z_]+')\s*=\s*'((?:[^']|'')*)'/g)) texts.push(m[1].replace(/''/g, "'"));
      const walk = (d) => {
        for (const e of fs.readdirSync(d, { withFileTypes: true })) {
          const p = path.join(d, e.name);
          if (e.isDirectory()) walk(p);
          else if (e.name.endsWith('.ps1')) {
            for (const m of fs.readFileSync(p, 'utf8').matchAll(/-Hint '((?:[^']|'')*)'/g)) texts.push(m[1].replace(/''/g, "'"));
          }
        }
      };
      walk(src);
      assert.ok(texts.length > 100, `found ${texts.length} hints`);
      const params = new Set(real.anyParam.keys());
      const problems = [];
      for (const t of texts) {
        const out = rw(t);
        const noQuotes = out.replace(/(?<![A-Za-z0-9])'[^']*'(?![A-Za-z0-9])/g, "''");
        for (const m of noQuotes.matchAll(/(?<![A-Za-z0-9_\\-])-([A-Z][A-Za-z]+)/g)) {
          if (params.has(m[1])) problems.push(`-${m[1]} left in: ${out}`);
        }
        for (const m of out.matchAll(/\b([A-Z][A-Za-z]+) (?:的|在) \1\b/g)) problems.push(`doubled ${m[1]}: ${out}`);
      }
      assert.deepEqual(problems, []);
    });

    // review S5: what must NOT be rewritten
    test('counter-examples: code, plain words, quoted text and paths stay as they are', () => {
      assert.equal(rw('x := -Value'), 'x := -Value');
      assert.equal(rw('x=-Value; y > -Name'), 'x=-Value; y > -Name');
      // '=' with blanks around it in prose is no operator
      assert.equal(rw('invalid-selection = -Selection per object'), 'invalid-selection = Selection per object');
      assert.equal(rw("set it with 'x := -Value'"), "set it with 'x := -Value'");
      // a lone parameter followed by a plain word: the word is not its value
      assert.equal(rw('-Path and then retry'), 'Path and then retry');
      // after a cmdlet: a lower-case English word is not a value
      assert.equal(rw('Get-TcTreeItem -Path and then retry'), 'LookupTreeItem Path=<Path> and then retry');
      // paths with ' -Name' inside, in quotes and outside
      assert.equal(rw("copy 'C:\\Proj\\My -Name dir\\x.plcproj' back"), "copy 'C:\\Proj\\My -Name dir\\x.plcproj' back");
      assert.equal(rw('copy C:\\Proj\\My -Name dir\\x.plcproj back'), 'copy C:\\Proj\\My -Name dir\\x.plcproj back');
      assert.equal(
        rw("Import-TcPlcOpen -FilePath 'C:\\Proj\\My -Name dir\\a.xml' -Option Replace"),
        "ImportPlcOpen FilePath='C:\\Proj\\My -Name dir\\a.xml' Option=Replace"
      );
      // an unquoted path value: a following -X that is not a parameter of the tool ends the call
      assert.equal(rw('Export-TcPlcOpen -FilePath C:\\Proj\\My -Name dir\\a.xml'), 'ExportPlcOpen FilePath=C:\\Proj\\My -Name dir\\a.xml');
      // identifier-like and numeric values after a cmdlet are still values
      assert.equal(rw('Add-TcPlcTask -Name FastTask -CycleTimeUs 1000'), 'AddPlcTask Name=FastTask CycleTimeUs=1000');
      assert.equal(rw("Get-TcTreeItem -Path TIPC^P^P Project"), 'LookupTreeItem Path=TIPC^P^P Project');
      // contractions are no quotes
      assert.equal(rw("doesn't matter: give -Name"), "doesn't matter: give Name");
    });

    test('rewriteResultHints covers message, verifyHint, warnings, restore, how, buildRequired', () => {
      const r = {
        success: false,
        error: { code: 'X', message: 'or change it with Write-TcPouCode -PouPath FB_X', hint: '重跑 Add-TcPlcTask -DryRun $false' },
        data: {
          verifyHint: 'After Enable-TcConfig -Force',
          warnings: ['then Reset-TcSolution.'],
          backup: { restore: 'Import-TcPlcOpen -Option Replace -DryRun $false', diskOnly: [{ how: 'run Reset-TcSolution' }] },
          buildRequired: 'PLC code changed by Add-TcInterface I_A',
          code: 'Add-TcPou stays',
          path: 'C:\\Add-TcPou'
        }
      };
      rewriteResultHints(r, real);
      assert.equal(r.error.message, 'or change it with WritePouCode PouPath=FB_X');
      assert.equal(r.error.hint, '重跑 AddPlcTask DryRun=false');
      assert.equal(r.data.verifyHint, 'After EnableConfig Force=true');
      assert.deepEqual(r.data.warnings, ['then ResetSolution.']);
      assert.equal(r.data.backup.restore, 'ImportPlcOpen Option=Replace DryRun=false');
      assert.equal(r.data.backup.diskOnly[0].how, 'run ResetSolution');
      assert.equal(r.data.buildRequired, 'PLC code changed by AddInterface I_A');
      assert.equal(r.data.code, 'Add-TcPou stays');
      assert.equal(r.data.path, 'C:\\Add-TcPou');
    });
  });

  // phase3-4.6 N4: the AddAdsRoute password messages must read as MCP after the rewrite (no
  // PowerShell-only '-Password', every '-Param' turned into the MCP spelling)
  test('AddAdsRoute password / ProjectRoute messages: MCP spelling, no -Password (4.6 N4)', () => {
    const real = buildCmdletNameMap(loadToolCatalog(path.join(__dirname, '..', 'tools.json')));
    const src = fs.readFileSync(path.join(__dirname, '..', '..', 'src', 'TwinCATAutomation', 'Public', 'Add-TcAdsRoute.ps1'), 'utf8');
    const msgs = [...src.matchAll(/-ErrorMessage '([^']*(?:Password|ProjectRoute sends)[^']*)'/g)].map((m) => m[1]);
    assert.ok(msgs.length >= 3, `found ${msgs.length} messages`);
    for (const msg of msgs) {
      const out = rewriteResultHints({ success: false, error: { code: 'ROUTE_PASSWORD_MISSING', message: msg } }, real).error.message;
      assert.doesNotMatch(out, /(^|\s)-[A-Z][A-Za-z]+/, `PowerShell parameter left in: ${out}`);
      assert.doesNotMatch(out, /-Password/, out);
      assert.match(out, /PasswordEnv/, out);
      // review N5: nothing the MCP caller cannot do (the SecureString path is PowerShell only)
      if (msg.startsWith('AddRoute needs')) assert.doesNotMatch(out, /SecureString|PowerShell/, out);
    }
    const none = msgs.find((m) => m.startsWith('AddRoute needs'));
    assert.equal(rewriteHintCmdletNames(none, real), 'AddRoute needs a password source: PasswordEnv names the environment variable that holds the route password; nothing was sent.');
  });

  test('rewriteResultHints: error.hint, nested steps, data.hint, harmless on junk', () => {
    const a = { success: false, error: { code: 'X', hint: '呼叫 Connect-TcAds' } };
    assert.equal(rewriteResultHints(a, names), a);
    assert.equal(a.error.hint, '呼叫 ConnectAds');
    const b = { success: false, data: { steps: [{ result: { error: { hint: 'Reset-TcSolution' } } }] } };
    rewriteResultHints(b, names);
    assert.equal(b.data.steps[0].result.error.hint, 'ResetSolution');
    const c = { success: true, data: { hint: 'try Enter-TcPlcOnline' } };
    rewriteResultHints(c, names);
    assert.equal(c.data.hint, 'try PlcLogin');
    assert.equal(rewriteResultHints(null, names), null);
    assert.equal(rewriteResultHints('Reset-TcSolution', names), 'Reset-TcSolution');
    assert.deepEqual(rewriteResultHints({ success: true, data: { a: 1 } }, names), { success: true, data: { a: 1 } });
  });
});

// #86: Get-TcIdeModalDialog is a public cmdlet but has no catalog tool (the composite tool
// GetIdeModalDialog serves it), so hints that name it are rewritten through the extra map in index.js.
describe('Get-TcIdeModalDialog hints (#86)', () => {
  const catalogReal = loadToolCatalog(path.join(__dirname, '..', 'tools.json'));
  const extra = { 'Get-TcIdeModalDialog': 'GetIdeModalDialog' };
  const names = buildCmdletNameMap(catalogReal, extra);
  const rw = (s) => rewriteHintCmdletNames(s, names);

  test('index.js passes the same extra map', () => {
    const src = fs.readFileSync(path.join(__dirname, '..', 'index.js'), 'utf8');
    assert.match(src, /buildCmdletNameMap\(catalog, \{ 'Get-TcIdeModalDialog': 'GetIdeModalDialog' \}\)/);
  });

  test('tools.json has no catalog tool for it; the composite owns the name', () => {
    assert.equal(catalogReal.has('GetIdeModalDialog'), false);
    assert.equal(catalogReal.byCmdlet.has('Get-TcIdeModalDialog'), false);
    assert.equal(names.get('Get-TcIdeModalDialog'), 'GetIdeModalDialog');
  });

  test('IDE_BUSY / IDE_MODAL_DIALOG style hints become GetIdeModalDialog', () => {
    assert.equal(
      rw('先 Get-TcIdeModalDialog -ProcessId <data.ideProcessId> 看是哪個視窗(reload-prompt -> Reset-TcSolution)'),
      '先 GetIdeModalDialog ProcessId=<data.ideProcessId> 看是哪個視窗(reload-prompt -> ResetSolution)'
    );
    const r = rewriteResultHints({
      success: false,
      error: { code: 'IDE_BUSY', message: 'm', hint: '先 Get-TcIdeModalDialog 看 kind,再 Reset-TcSolution' }
    }, names);
    assert.equal(r.error.hint, '先 GetIdeModalDialog 看 kind,再 ResetSolution');
    assert.doesNotMatch(JSON.stringify(r), /Get-TcIdeModalDialog/);
  });

  test('every hint in ConvertTo-TcAdsErrorCode.ps1 that names the cmdlet is rewritten completely', () => {
    const file = path.join(__dirname, '..', '..', 'src', 'TwinCATAutomation', 'Private', 'ConvertTo-TcAdsErrorCode.ps1');
    const lines = fs.readFileSync(file, 'utf8').split(/\r?\n/).filter((l) => l.includes('Get-TcIdeModalDialog'));
    assert.ok(lines.length > 10, `expected many hints naming the cmdlet, found ${lines.length}`);
    for (const line of lines) {
      const out = rw(line);
      assert.doesNotMatch(out, /Get-TcIdeModalDialog/, line);
      assert.match(out, /GetIdeModalDialog/, line);
    }
  });
});