# Unit: PR #362 final review (codex), items 1 and 3, through the REAL path: Get-TcErrorListViaCom -> Read-TcErrorListCom ->
# ErrorListComCore.Run (the real C#) -> Get-TcErrorListComVerdict. Only the IErrorListSource is scripted (no IDE, no EnvDTE).
#   C  item 1: the second look at the Error rows (ErrorsStableMs > 0, the "flapping" build of e350cc5) must not drop a Count that is not 0:
#      all-on 1, one flag at a time 0+1+0, all-on again 2, the Error view's FIRST Count of the second look 1, then 0 -> not verified
#   U  item 3: an Error row read whole once (Count before and after the rows 1, a real load-error row) and never again must not be left out:
#      errorsUnconfirmed > 0 -> not verified (the read itself is not longer: the reading time is checked here too)
#   powershell.exe -NoProfile -File tests/Unit/errorlist-confirm-unconfirmed-362.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
$stateRoot = Join-Path $env:TEMP ("tcauto-unit-r15-362-{0}" -f [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $stateRoot -Force
$env:TCAUTO_STATE_DIR = Join-Path $stateRoot 'state'
. (Join-Path $PSScriptRoot 'lib\UnitIsolation.ps1') -Caller $PSCommandPath -CallerArgs $PSBoundParameters; if ($null -ne $TcUnitChildExit) { exit $TcUnitChildExit }   # #118: own TCAUTO_STATE_DIR, never the real state
Import-Module (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\TwinCATAutomation.psm1') -Force -WarningAction SilentlyContinue
$mod = Get-Module TwinCATAutomation
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 900) { $Detail = $Detail.Substring(0, 900) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}
function J($o) { $o | ConvertTo-Json -Compress -Depth 6 }

$fake = @'

namespace TcAutomation
{
    // A scripted Error List. A "view" is the set of flags at a Count() ("EWM" all on, "E" errors only, ...); every change of the view at a Count()
    // starts a new entry of that view (E1, E2, ...).
    public sealed class R15State
    {
        public bool[] Flags = new bool[] { true, true, true };
        public List<ErrorListComRow> Errs = new List<ErrorListComRow>();
        public List<ErrorListComRow> Warns = new List<ErrorListComRow>();
        public List<ErrorListComRow> Msgs = new List<ErrorListComRow>();
        public Dictionary<string, int> Entries = new Dictionary<string, int>();
        public string View = "";
        public int CallsInEntry;
        public System.Diagnostics.Stopwatch EntryClock = new System.Diagnostics.Stopwatch();
        public int AllExtraFrom;            // > 0: the all-on view shows Extra from this entry on (a row that arrived)
        public ErrorListComRow Extra;
        public int FirstCountEntry;         // > 0: in this entry of the Error view the FIRST Count shows Phantom too (item 1)
        public int OnceEntry;               // > 0: in this entry of the Error view, from OnceAtMs on, Phantom is there for one whole reading (item 3)
        public int OnceAtMs;
        public int OnceState;               // 0 not yet, 1 counted, 2 rows read, 3 counted after the rows, 4 gone
        public ErrorListComRow Phantom;
        public List<string> Log = new List<string>();
    }

    sealed class R15Source : IErrorListSource
    {
        readonly R15State st;
        List<ErrorListComRow> shown = new List<ErrorListComRow>();
        public R15Source(R15State s) { st = s; }
        public bool Open(out string caption) { caption = "Error List"; return true; }
        public bool Create(out string caption) { caption = "Error List"; return true; }
        public bool RestoreHidden() { return true; }
        public bool GetFlag(int i) { return st.Flags[i]; }
        public void SetFlag(int i, bool v) { st.Flags[i] = v; }
        public int Count()
        {
            string v = (st.Flags[0] ? "E" : "") + (st.Flags[1] ? "W" : "") + (st.Flags[2] ? "M" : "");
            if (v != st.View)
            {
                st.View = v;
                int n;
                st.Entries.TryGetValue(v, out n);
                st.Entries[v] = n + 1;
                st.CallsInEntry = 0;
                st.EntryClock.Reset(); st.EntryClock.Start();
            }
            st.CallsInEntry++;
            int entry = st.Entries[v];
            shown = new List<ErrorListComRow>();
            if (st.Flags[0]) shown.AddRange(st.Errs);
            if (st.Flags[1]) shown.AddRange(st.Warns);
            if (st.Flags[2]) shown.AddRange(st.Msgs);
            if (v == "EWM" && st.AllExtraFrom > 0 && entry >= st.AllExtraFrom) shown.Add(st.Extra);
            if (v == "E" && entry == st.FirstCountEntry && st.CallsInEntry == 1) shown.Add(st.Phantom);
            if (v == "E" && entry == st.OnceEntry)
            {
                if (st.OnceState == 0 && st.EntryClock.ElapsedMilliseconds >= st.OnceAtMs) st.OnceState = 1;
                else if (st.OnceState == 1) st.OnceState = 4;      // counted, no row read: gone (not one whole reading)
                else if (st.OnceState == 2) st.OnceState = 3;
                else if (st.OnceState == 3) st.OnceState = 4;
                if (st.OnceState == 1 || st.OnceState == 3) shown.Add(st.Phantom);
            }
            st.Log.Add(v + entry + "=" + shown.Count);
            return shown.Count;
        }
        public ErrorListComRow RowAt(int i, bool withLevel)
        {
            if (st.OnceState == 1) st.OnceState = 2;
            return shown[i - 1];
        }
        public void Dispose() { }
    }

    // same name and signature as the real adapter: Read-TcErrorListCom calls it
    public static class ErrorListComReader
    {
        public static R15State State = new R15State();
        public static ErrorListComResult Read(object dte, ErrorListComOptions o, bool[] originalFlags)
        {
            using (var s = new R15Source(State)) return ErrorListComCore.Run(s, o, originalFlags);
        }
        public static ErrorListComRow Row(string d, string file, int line)
        {
            var r = new ErrorListComRow(); r.Description = d; r.FileName = file; r.Line = line; r.Column = 1; r.Project = "Plc"; r.Level = 2; return r;
        }
    }
}
'@
$core = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\Private\ErrorListComCore.cs'))
Add-Type -TypeDefinition ($core + $fake) -ErrorAction Stop

& $mod {
    $script:TcDte = [PSCustomObject]@{ Version = '17.0' }
    $script:TcIdeConnected = $true
    $script:TcIdeProcessId = $PID
    function script:Initialize-TcErrorListComTypes { [CmdletBinding()] param([int]$IdeProcessId) [PSCustomObject]@{ ok = $true; reason = $null } }
    function script:Get-TcBuildOutputPane { [CmdletBinding()] param($Dte) [PSCustomObject]@{ status = 'unreadable'; text = '' } }
    # the waits of the reader, scaled down (the real ones: settle 100, zero hold 2000, watch 15000, confirm 5000, Error rows limit 60000)
    $script:TcErrorListComSettleMs = 20
    $script:TcErrorListZeroHoldMs = 150
    $script:TcErrorListErrorsObserveMs = 400
    $script:TcErrorListConfirmMs = 300
    $script:TcErrorListErrorsMaxMs = 6000
    $script:TcErrorListRetryMs = 0
    $script:TcErrorListAllCatchUpMs = 0
}
$pane = "Build complete -- 0 errors, 1 warnings`n========== Build: 1 succeeded, 0 failed, 0 up-to-date, 0 skipped =========="
function New-State {
    $s = New-Object TcAutomation.R15State
    $s.Warns.Add([TcAutomation.ErrorListComReader]::Row('W unused variable', 'C:\p\MAIN.TcPOU (Impl)', 7))
    $s.Phantom = [TcAutomation.ErrorListComReader]::Row("Object 'FB_Broken' could not be loaded", 'C:\p\POUs\FB_Broken.TcPOU', 0)
    $s.Extra = [TcAutomation.ErrorListComReader]::Row('W arrived', 'C:\p\MAIN.TcPOU (Impl)', 9)
    [TcAutomation.ErrorListComReader]::State = $s
    $s
}
function ViaCom([hashtable]$p) { & $mod { param($h) Get-TcErrorListViaCom @h } $p }
function RS($r, $s) {
    $c = $r.comRead
    J @{ accepted = $r.accepted; reason = $r.reason; ms = $r.elapsedMs; comReason = $(if ($c) { $c.reason }); stage = $(if ($c) { $c.stage })
        unconfirmed = $(if ($c -and $c.listRefilled) { $c.listRefilled.errorsUnconfirmed }); errors = $(if ($r.data) { @($r.data.errors).Count })
        notes = $(if ($r.data -and $r.data.comRead) { @($r.data.comRead.notes) -join ' / ' }); log = ($s.Log | Select-Object -Last 40) -join ' ' }
}

# --- C: item 1, the second look at the Error rows
$s = New-State
$s.AllExtraFrom = 2; $s.FirstCountEntry = 2
$r = ViaCom @{ IncludeMessages = $true; BuildPaneText = $pane; RequireBuildSummary = $true; ErrorsStableMs = 300; MaxMs = 20000 }
$seen = @($s.Log | Where-Object { $_ -eq 'E2=1' }).Count -eq 1
Check 'C0 the script ran as the review says: all-on 1, Error view 0, all-on again 2, the first Count of the second Error look 1' ($seen -and ($s.Log -contains 'EWM1=1') -and ($s.Log -contains 'EWM2=2') -and ($s.Log -contains 'E1=0')) (RS $r $s)
Check 'C1 a Count of 1 in the second look at an empty Error view is not dropped: not accepted, list-changing (ERRORLIST_UNVERIFIED), not errorsConfirmed' (-not $r.accepted -and [string]$r.reason -match '^com-read-failed:list-changing') (RS $r $s)
$code = & $mod { param($x) Get-TcErrorListComFailureCode -Reason $x } ([string]$r.reason)
Check 'C1b its failure code is ERRORLIST_UNVERIFIED (read, but not provably the whole list)' ($code -eq 'ERRORLIST_UNVERIFIED') $code
# the same read without the Count of 1: confirmed and accepted (the rule does not block every second look)
$s = New-State
$s.AllExtraFrom = 2
$r = ViaCom @{ IncludeMessages = $true; BuildPaneText = $pane; RequireBuildSummary = $true; ErrorsStableMs = 300; MaxMs = 20000 }
Check 'C2 the same read, the Error view 0 at every Count of the second look: accepted, the Error rows confirmed by the second look' ($r.accepted -and @($r.data.errors).Count -eq 0 -and (@($r.data.comRead.notes) -join ' ') -match 'read twice and did not change') (RS $r $s)
# one Error row: the second look counts 2 once (a row more than confirmed) -> that look does not confirm; the Error rows are read again (a new row
# would be read then, settle-cap G3 / G4); here it was gone: the result has the 1 row of the build, never 0
$s = New-State
$s.Errs.Add([TcAutomation.ErrorListComReader]::Row('C0001 undefined x', 'C:\p\MAIN.TcPOU (Impl)', 3))
$s.AllExtraFrom = 2; $s.FirstCountEntry = 2
$pane1 = "Build complete -- 1 errors, 1 warnings`n========== Build: 0 succeeded, 1 failed, 0 up-to-date, 0 skipped =========="
$r = ViaCom @{ IncludeMessages = $true; BuildPaneText = $pane1; RequireBuildSummary = $true; ErrorsStableMs = 300; MaxMs = 20000; ExpectErrors = $true }
Check 'C3 one Error row, the second look counts 2 once: not confirmed by that look, the Error rows read again (E3); never accepted without the error row' (($s.Log -contains 'E2=2') -and @($s.Log | Where-Object { $_ -like 'E3=*' }).Count -gt 0 -and ((-not $r.accepted) -or @($r.data.errors).Count -eq 1)) (RS $r $s)

# --- U: item 3, an Error row read whole once
$s = New-State
$s.OnceEntry = 1; $s.OnceAtMs = 250
$sw = [Diagnostics.Stopwatch]::StartNew()
$r = ViaCom @{ IncludeMessages = $true; BuildPaneText = $pane; RequireBuildSummary = $true; MaxMs = 20000 }
$ms = $sw.ElapsedMilliseconds
Check 'U0 the script ran: the load-error row was in one whole reading of the Error view (Count 1 before and after its row) and then gone' ($s.OnceState -eq 4 -and ($s.Log -contains 'E1=1')) (RS $r $s)
Check 'U1 an Error row read whole once and never again is not left out: not accepted, errors-unconfirmed' (-not $r.accepted -and [string]$r.reason -match '^errors-unconfirmed') (RS $r $s)
$code = & $mod { param($x) Get-TcErrorListComFailureCode -Reason $x } ([string]$r.reason)
$hint = & $mod { param($x) Get-TcErrorListComHint -Reason $x } ([string]$r.reason)
$next = & $mod { param($x) Get-TcCheckUnverifiedNextStep -Reason $x } ([string]$r.reason)
Check 'U1b ERRORLIST_UNVERIFIED with the "list changed during the read" hint (GetBuildErrors and CheckAllObjects)' ($code -eq 'ERRORLIST_UNVERIFIED' -and $hint -match '^Error List' -and $next -match '^Error List') "$code | $hint | $next"
# reading time: the rule is in the verdict, the read stops where it stopped before (observe 400 + zero holds, no wait for the Error rows limit 6000)
Check 'U2 the read is not longer: it ends well before the Error rows limit (6000 ms scaled; 60 s real)' ($ms -lt 3000) "ms=$ms"
$s = New-State
$sw = [Diagnostics.Stopwatch]::StartNew()
$r = ViaCom @{ IncludeMessages = $true; BuildPaneText = $pane; RequireBuildSummary = $true; MaxMs = 20000 }
$ms0 = $sw.ElapsedMilliseconds
Check 'U3 the same read without the row: accepted, 0 errors' ($r.accepted -and @($r.data.errors).Count -eq 0) (RS $r $s)
"reading time: with the row once $ms ms, without it $ms0 ms"

"failed: $fail"
exit $fail
