# Unit: Error List rows that come back empty are not rows that were read (re #345; measured 2026-12-17, VS2022 + XAE 4026: 481 of 485 Error rows of a
# CheckAllObjects came back without text, file and project, and had all of it when the list was read again a minute later).
# No IDE / runtime: ErrorListComCore.cs is compiled alone and driven with a fake source; the PowerShell side runs with the DTE / reader mocked.
#   R  the reader (C#): empty rows are read again within a limit; what stays empty is no proof (Error rows) or marks the warnings incomplete
#   W  WaitSettled (C#): a busy IDE (RPC_E_CALL_REJECTED) is asked again within the limit of the wait
#   M  the module around the reader: the settings go in, the numbers come out
#   V  GetBuildErrors / BuildProject / CheckAllObjects (PowerShell) with rows that stayed empty: not verified, no count of the rows that had text
#   U  the UI Automation scan with empty rows: ERRORLIST_INCOMPLETE
#   powershell.exe -NoProfile -File tests/Unit/errorlist-blank-rows-345.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
$stateRoot = Join-Path $env:TEMP ("tcauto-unit-blank345-{0}" -f [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $stateRoot -Force
$env:TCAUTO_STATE_DIR = Join-Path $stateRoot 'state'
. (Join-Path $PSScriptRoot 'lib\UnitIsolation.ps1') -Caller $PSCommandPath -CallerArgs $PSBoundParameters; if ($null -ne $TcUnitChildExit) { exit $TcUnitChildExit }   # #118: own TCAUTO_STATE_DIR, never the real state
Import-Module (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\TwinCATAutomation.psm1') -Force -WarningAction SilentlyContinue
$mod = Get-Module TwinCATAutomation
$stateRoot = & $mod { param($p) Get-TcLongPath $p } $stateRoot
$env:TCAUTO_STATE_DIR = Join-Path $stateRoot 'state'
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 600) { $Detail = $Detail.Substring(0, 600) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}
function J($o) { $o | ConvertTo-Json -Compress -Depth 6 }
function Prop($o, [string]$n) { if ($null -ne $o -and $null -ne $o.PSObject.Properties[$n]) { $o.$n } else { $null } }

$fake = @'

namespace TcAutomation
{
    // Severity lists whose last rows have no content until BlankMs after the first Count (-1 = never). What a row says is decided by the Count before it.
    public sealed class BlankState
    {
        public bool[] Flags = new bool[] { true, true, true };
        public int[] Rows = new int[3];         // errors / warnings / messages
        public int[] BlankTail = new int[3];    // how many of the last rows are empty
        public int BlankMs = -1;
        public bool KeepFile;                   // an empty row still has its file (only the text is missing)
        public int GrowErrorsAtCount;           // an error row arrives just before this Count
        public int BlankAgainViews;             // > 0: the error rows are empty only from this 'only errors' view on
        public int BlankAgainViewsTo = 2147483647;   // with BlankAgainViews: and up to this view
        public int IndexErrors;                 // the first n passes over the rows end with an index error at row IndexErrorAt (-1 = all of them)
        public int IndexErrorAt = 1;
        public int IndexErrorKind;              // 0 IndexOutOfRangeException (what 0x80131508 becomes), 1 COMException 0x80131508, 2 COMException DISP_E_BADINDEX, 3 COMException E_FAIL (no index error)
        public int ClearedMs;                   // the list is empty (Count 0) until so long after the first Count, in every view
        public int ErrorsClearedMs;             // every 'only errors' view is empty for so long after it was entered
        public int ClearedFrom, ClearedTo;      // and for the Counts From..To (1-based)
        public int CycleMs, CycleClearMs;       // > 0: every CycleMs the IDE clears the list for CycleClearMs and fills it again; rows taken before that are empty
        public int RowDelayMs;
        public bool CapGrows;                   // a warning arrives between two readings of the warnings, at the end of the list
        public int OtherTextReads;              // the first n whole readings of the only-errors view say something else in row 1
        public int Counts, RowReads, ErrorViews, IndexThrown, PendingWarnings, PendingCounts;
    }

    sealed class BlankSource : IErrorListSource
    {
        readonly BlankState st;
        readonly System.Diagnostics.Stopwatch clock = new System.Diagnostics.Stopwatch();
        System.Collections.Generic.List<ErrorListComRow> shown = new System.Collections.Generic.List<ErrorListComRow>();
        bool wasErrors;
        long viewAt, shownAt;
        public BlankSource(BlankState s) { st = s; }
        public bool Open(out string caption) { caption = "Error List"; return true; }
        public bool Create(out string caption) { caption = "Error List"; return true; }
        public bool RestoreHidden() { return true; }
        public bool GetFlag(int i) { return st.Flags[i]; }
        public void SetFlag(int i, bool v) { st.Flags[i] = v; }
        public int Count()
        {
            if (!clock.IsRunning) clock.Start();
            if (++st.Counts == st.GrowErrorsAtCount) st.Rows[0]++;
            // counted from the second Count on after the reading it belongs to: the list looks still within one reading
            if (st.PendingWarnings > 0 && ++st.PendingCounts == 2) { st.Rows[1] += st.PendingWarnings; st.PendingWarnings = 0; st.PendingCounts = 0; }
            bool only = st.Flags[0] && !st.Flags[1] && !st.Flags[2];
            if (only && !wasErrors) { st.ErrorViews++; viewAt = clock.ElapsedMilliseconds; }
            wasErrors = only;
            bool blankNow = (st.BlankMs < 0 || clock.ElapsedMilliseconds < st.BlankMs) && (st.BlankAgainViews == 0 || (only && st.ErrorViews >= st.BlankAgainViews && st.ErrorViews <= st.BlankAgainViewsTo));
            shown = new System.Collections.Generic.List<ErrorListComRow>();
            shownAt = clock.ElapsedMilliseconds;
            if (shownAt < st.ClearedMs || (only && shownAt - viewAt < st.ErrorsClearedMs) || (st.Counts >= st.ClearedFrom && st.Counts <= st.ClearedTo)) return 0;
            if (st.CycleMs > 0 && shownAt % st.CycleMs < st.CycleClearMs) return 0;
            for (int sev = 0; sev < 3; sev++)
            {
                if (!st.Flags[sev]) continue;
                for (int i = 1; i <= st.Rows[sev]; i++)
                {
                    var r = new ErrorListComRow(); r.Level = 2;
                    bool blank = blankNow && i > st.Rows[sev] - st.BlankTail[sev];
                    if (!blank) { r.Description = "EWM"[sev] + " row " + i; r.Line = i; }
                    if (!blank || st.KeepFile) { r.FileName = "C:\\p\\MAIN.TcPOU"; r.Project = "p\\plc.plcproj"; }
                    if (blank && !st.KeepFile) { r.Description = ""; r.FileName = ""; r.Project = ""; }
                    shown.Add(r);
                }
            }
            return shown.Count;
        }
        public ErrorListComRow RowAt(int i, bool withLevel)
        {
            st.RowReads++;
            if (st.CapGrows && i == 1 && st.Flags[1] && !st.Flags[0]) st.PendingWarnings++;
            if (st.RowDelayMs > 0) System.Threading.Thread.Sleep(st.RowDelayMs);
            if (i == st.IndexErrorAt && (st.IndexErrors < 0 || st.IndexThrown < st.IndexErrors))
            {
                st.IndexThrown++;
                if (st.IndexErrorKind == 1) throw new System.Runtime.InteropServices.COMException("index", unchecked((int)0x80131508));
                if (st.IndexErrorKind == 2) throw new System.Runtime.InteropServices.COMException("index", unchecked((int)0x8002000B));
                if (st.IndexErrorKind == 3) throw new System.Runtime.InteropServices.COMException("fail", unchecked((int)0x80004005));
                throw new System.IndexOutOfRangeException();
            }
            if (st.CycleMs > 0 && clock.ElapsedMilliseconds / st.CycleMs != shownAt / st.CycleMs) return new ErrorListComRow();
            if (i == 1 && wasErrors && st.OtherTextReads > 0) { st.OtherTextReads--; var r = new ErrorListComRow(); r.Description = "old " + st.OtherTextReads; return r; }
            return shown[i - 1];
        }
        public void Dispose() { }
    }

    // A list that stands still behind an IDE that rejects some calls.
    public sealed class BusyState
    {
        public int OpenBusy, FlagBusy, CountBusyFrom, CountBusyTo;   // the first n calls are rejected; Count calls From..To (1-based)
        public int HResult = unchecked((int)0x80010001);
        public int Opens, FlagReads, Counts;
    }
    sealed class BusySource : IErrorListSource
    {
        readonly BusyState st;
        public BusySource(BusyState s) { st = s; }
        System.Exception Busy() { return new System.Runtime.InteropServices.COMException("busy", st.HResult); }
        public bool Open(out string caption) { caption = "Error List"; if (++st.Opens <= st.OpenBusy) throw Busy(); return true; }
        public bool Create(out string caption) { caption = "Error List"; return false; }
        public bool RestoreHidden() { return true; }
        public bool GetFlag(int i) { if (++st.FlagReads <= st.FlagBusy) throw Busy(); return true; }
        public void SetFlag(int i, bool v) { }
        public int Count() { st.Counts++; if (st.Counts >= st.CountBusyFrom && st.Counts <= st.CountBusyTo) throw Busy(); return 7; }
        public ErrorListComRow RowAt(int i, bool withLevel) { return new ErrorListComRow(); }
        public void Dispose() { }
    }

    // stands in for ErrorListComReader.cs (it needs EnvDTE): what the module passes to the reader and makes of its result
    public static class ErrorListComReader
    {
        public static BlankState State;
        public static ErrorListComOptions Options;
        public static ErrorListComResult Read(object dte, ErrorListComOptions o, bool[] f) { Options = o; using (var s = new BlankSource(State)) return ErrorListComCore.Run(s, o, f); }
        public static ErrorListSettleResult WaitSettled(object dte, ErrorListSettleOptions o)
        {
            var r = new ErrorListSettleResult(); r.Ok = true; r.StartCount = 1; r.EndCount = 2; r.BusyRetries = 3; r.NewRows.Add(new ErrorListComRow()); return r;
        }
    }

    public static class BlankFakes
    {
        public static ErrorListComResult Read(BlankState st, ErrorListComOptions o) { using (var s = new BlankSource(st)) return ErrorListComCore.Run(s, o, null); }
        public static ErrorListSettleResult Wait(BusyState st, ErrorListSettleOptions o) { using (var s = new BusySource(st)) return ErrorListComCore.WaitSettled(s, o); }
    }
}
'@
$core = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\Private\ErrorListComCore.cs'))
Add-Type -TypeDefinition ($core + $fake) -ErrorAction Stop

function New-Blank([int]$E, [int]$W, [int]$M, [int]$BE, [int]$BW, [int]$BM, [int]$Ms) {
    $s = New-Object TcAutomation.BlankState
    $s.Rows = [int[]]@($E, $W, $M); $s.BlankTail = [int[]]@($BE, $BW, $BM); $s.BlankMs = $Ms
    $s
}
function Read-Blank($State, [int]$RetryMs = 20, [int]$MaxMs = 3000, [switch]$Confirm, [int]$Budget = 20000, [int]$HoldMs = 0, [switch]$Expect) {
    $o = New-Object TcAutomation.ErrorListComOptions
    $o.SettleMs = 1; $o.MaxMs = $Budget; $o.CapMs = $Budget; $o.ReserveMs = 0
    $o.ErrorsExpected = [bool]$Expect; $o.RetryMs = $RetryMs; $o.ErrorsMaxMs = $MaxMs
    $o.ZeroHoldMs = $HoldMs
    if ($Confirm) { $o.ConfirmErrors = $true; $o.ConfirmAlways = $true }
    [TcAutomation.BlankFakes]::Read($State, $o)
}
function RS($r) { J @{ ok = $r.Ok; reason = $r.Reason; stage = $r.Stage; e = $r.ErrorCount; w = $r.WarningCount; rows = $r.Errors.Count; ec = $r.ErrorsComplete; wc = $r.WarningsComplete; all = $r.AllCount; m = $r.MessageCount; err = $r.Error; idx = (Prop $r 'IndexErrors'); fz = (Prop $r 'FalseZeros'); be = (Prop $r 'BlankErrors'); bw = (Prop $r 'BlankWarnings'); bm = (Prop $r 'BlankMessages'); seen = (Prop $r 'BlankSeen'); wait = (Prop $r 'BlankWaitMs'); ms = $r.Ms } }
function HasBlank($rows) { @($rows | Where-Object { [string]::IsNullOrWhiteSpace($_.Description) }).Count }

try {
    # --- R: the reader ---
    $s = New-Blank 485 2 0 481 0 0 400
    $r = Read-Blank $s
    Check 'R1 481 of 485 Error rows are empty for 400 ms: read again until they have content, all 485 complete' ($r.Ok -and $r.ErrorsComplete -and $r.Errors.Count -eq 485 -and (HasBlank $r.Errors) -eq 0 -and $r.ErrorCount -eq 485) (RS $r)
    Check 'R1 the result says that rows were empty (seen 481, none left) and how long it waited' ((Prop $r 'BlankSeen') -eq 481 -and (Prop $r 'BlankErrors') -eq 0 -and (Prop $r 'BlankWaitMs') -gt 0) (RS $r)
    $s = New-Blank 485 2 0 481 0 0 -1
    $r = Read-Blank $s -MaxMs 300
    Check 'R2 they stay empty: no read (blank-error-rows), the Error rows are not complete, 481 reported' (-not $r.Ok -and $r.Reason -eq 'blank-error-rows' -and -not $r.ErrorsComplete -and (Prop $r 'BlankErrors') -eq 481 -and $r.ErrorCount -eq 485) (RS $r)
    Check 'R2 it gave up at the limit (300 ms), not at once and not at the read budget (20 s)' ((Prop $r 'BlankWaitMs') -ge 200 -and $r.Ms -ge 270 -and $r.Ms -lt 8000) (RS $r)
    Check 'R2 the buttons are back' ($r.FlagsRestored) (RS $r)
    $s = New-Blank 3 0 0 1 0 0 -1; $s.KeepFile = $true
    $r = Read-Blank $s -MaxMs 100
    Check 'R3 a row with a file but without text is not read either' (-not $r.Ok -and $r.Reason -eq 'blank-error-rows') (RS $r)
    $s = New-Blank 2 100 0 0 24 0 400
    $r = Read-Blank $s
    Check 'R4 24 of 100 warnings are empty for 400 ms: all 100 read, warnings complete' ($r.Ok -and $r.WarningsComplete -and (HasBlank $r.Warnings) -eq 0 -and $r.Warnings.Count -eq 100) (RS $r)
    $s = New-Blank 2 100 5 0 24 2 -1
    $r = Read-Blank $s -MaxMs 1000 -Budget 4000
    Check 'R5 warnings and messages stay empty: the Error rows stand, warnings and messages are not complete, 24 and 2 reported' ($r.Ok -and $r.ErrorsComplete -and -not $r.WarningsComplete -and -not $r.MessagesComplete -and (Prop $r 'BlankWarnings') -eq 24 -and (Prop $r 'BlankMessages') -eq 2 -and (Prop $r 'BlankErrors') -eq 0) (RS $r)
    Check 'R5 they get the time the Error rows left (4 s in all), together and not each; the sum is not checked' ($r.OthersUnfinished -and $r.Ms -ge 3000 -and $r.Ms -lt 5000) (RS $r)
    $s = New-Blank 0 3 3 0 3 3 -1
    $r = Read-Blank $s -MaxMs 100
    Check 'R6 3 empty warnings and 3 empty messages are not "the same list": the read ends ok, both incomplete (not flags-not-effective)' ($r.Ok -and -not $r.WarningsComplete -and -not $r.MessagesComplete) (RS $r)
    # the second look at the Error rows: empty twice is no confirmation
    $s = New-Blank 5 2 0 5 0 0 -1; $s.BlankAgainViews = 2
    $r = Read-Blank $s -MaxMs 200 -Confirm
    Check 'R7 the Error rows had content, the second look sees empty rows: not confirmed, blank-error-rows' (-not $r.Ok -and -not $r.ErrorsConfirmed -and $r.Reason -eq 'blank-error-rows' -and (Prop $r 'BlankErrors') -eq 5) (RS $r)
    $s = New-Blank 5 2 0 5 0 0 -1
    $r = Read-Blank $s -MaxMs 200 -Confirm
    Check 'R7b empty in both looks is not "the same rows twice"' (-not $r.Ok -and -not $r.ErrorsConfirmed -and $r.Reason -eq 'blank-error-rows') (RS $r)
    $s = New-Blank 5 2 0 5 0 0 -1; $s.BlankAgainViews = 2; $s.BlankAgainViewsTo = 2
    $r = Read-Blank $s -MaxMs 100 -Confirm
    Check 'R7c only the second look stays empty: it ends there with blank-error-rows' (-not $r.Ok -and $r.Reason -eq 'blank-error-rows' -and (Prop $r 'BlankErrors') -eq 5 -and $s.ErrorViews -eq 2) (RS $r)
    $s = New-Blank 5 2 0 5 0 0 300; $s.GrowErrorsAtCount = 6
    $r = Read-Blank $s
    Check 'R8 an error row arrives while it waits for the empty ones: read again, all 6 there' ($r.Ok -and $r.ErrorCount -eq 6 -and $r.Errors.Count -eq 6 -and (HasBlank $r.Errors) -eq 0) (RS $r)
    $s = New-Blank 5 2 0 0 0 0 0
    $r = Read-Blank $s
    Check 'R9 a list without empty rows: no wait, every row read twice' ($r.Ok -and (Prop $r 'BlankWaitMs') -eq 0 -and (Prop $r 'BlankSeen') -eq 0 -and $s.RowReads -eq 14) "$(RS $r) reads=$($s.RowReads)"
    $s = New-Blank 5 0 0 5 0 0 -1
    $r = Read-Blank $s -MaxMs 60000 -Budget 1500
    Check 'R10 the limit of the whole read wins over the limit for empty rows: it ends in time, still blank-error-rows' (-not $r.Ok -and $r.Reason -eq 'blank-error-rows' -and $r.Ms -lt 5000) (RS $r)

    # --- X: the list is cleared and filled again while it is read (measured 2026-12-17: 34 of 92 new reads ended in 0x80131508) ---
    foreach ($k in 0, 1, 2) {
        $s = New-Blank 5 2 1 0 0 0 0; $s.IndexErrors = 4; $s.IndexErrorAt = 3; $s.IndexErrorKind = $k
        $r = Read-Blank $s
        Check "X1 index errors in the first 4 passes (kind $k): the list is taken again, all rows read" ($r.Ok -and $r.ErrorsComplete -and $r.Errors.Count -eq 5 -and $r.ErrorCount -eq 5 -and (Prop $r 'IndexErrors') -eq 4) (RS $r)
    }
    $s = New-Blank 5 2 1 0 0 0 0; $s.IndexErrors = -1
    $r = Read-Blank $s -MaxMs 300
    Check 'X2 index errors to the limit: list-changing, not com-error; nothing is complete' (-not $r.Ok -and $r.Reason -eq 'list-changing' -and -not $r.ErrorsComplete -and $r.Ms -ge 270 -and $r.Ms -lt 5000 -and $r.FlagsRestored) (RS $r)
    $s = New-Blank 5 2 1 0 0 0 0; $s.IndexErrors = -1; $s.IndexErrorKind = 3
    $r = Read-Blank $s
    Check 'X3 any other COM error is still com-error, at once' (-not $r.Ok -and $r.Reason -eq 'com-error' -and $s.IndexThrown -eq 1) (RS $r)
    $s = New-Blank 40 0 0 0 0 0 0; $s.CycleMs = 400; $s.CycleClearMs = 60; $s.RowDelayMs = 1
    $r = Read-Blank $s -HoldMs 200 -MaxMs 15000
    Check 'X4 cleared every 400 ms, rows taken before that are empty: never a list with empty or missing rows' (($r.Ok -and $r.Errors.Count -eq 40 -and (HasBlank $r.Errors) -eq 0) -or (-not $r.Ok -and -not $r.ErrorsComplete)) (RS $r)
    $s = New-Blank 5 2 1 0 0 0 0; $s.ClearedFrom = 5; $s.ClearedTo = 12
    $r = Read-Blank $s
    Check 'X5 cleared while the Error rows are read, 8 Counts long: waited for, all rows read' ($r.Ok -and $r.ErrorCount -eq 5 -and $r.Errors.Count -eq 5 -and $r.WarningCount -eq 2) (RS $r)

    # --- Z: Count 0 is not "no error" (measured: 15 of 43 stable Counts stood at 0 although the list had rows) ---
    $s = New-Blank 5 2 1 0 0 0 0; $s.ClearedMs = 150
    $r = Read-Blank $s -HoldMs 400
    Check 'Z1 everything is 0 for 150 ms: not taken for an empty list, 5 errors read' ($r.Ok -and $r.ErrorCount -eq 5 -and $r.Errors.Count -eq 5 -and (Prop $r 'FalseZeros') -gt 0) (RS $r)
    $s = New-Blank 5 0 0 0 0 0 0; $s.ErrorsClearedMs = 150
    $r = Read-Blank $s -HoldMs 400 -Confirm
    Check 'Z2 the Error view is 0 for 150 ms each time it is entered, with the second look: 5 errors read and confirmed' ($r.Ok -and $r.ErrorCount -eq 5 -and $r.ErrorsConfirmed) (RS $r)
    $s = New-Blank 0 0 0 0 0 0 0
    $r = Read-Blank $s -HoldMs 200
    Check 'Z3 a list that is really empty: ok with 0, after the hold' ($r.Ok -and $r.ErrorsComplete -and $r.ErrorCount -eq 0 -and $r.AllCount -eq 0 -and $r.Ms -ge 190 -and (Prop $r 'FalseZeros') -eq 0) (RS $r)
    $s = New-Blank 5 2 1 0 0 0 0; $s.ClearedMs = 400
    $r = Read-Blank $s -HoldMs 250
    Check 'Z11 the list comes back only after the Error view was believed to be empty: 0 + 0 + 0 = 0 is watched once more with all buttons on, 5 errors read' ($r.Ok -and $r.ErrorCount -eq 5 -and $r.AllCount -eq 8) (RS $r)
    $s = New-Blank 5 2 1 0 0 0 0; $s.ClearedFrom = 8; $s.ClearedTo = 8
    $r = Read-Blank $s
    Check 'Z12 the Count after the second reading is 0: that reading does not count, two more are made (4 x 5 rows, the others twice)' ($r.Ok -and $r.ErrorCount -eq 5 -and $s.RowReads -eq 26) "$(RS $r) reads=$($s.RowReads)"
    $s = New-Blank 0 100 4 0 0 0 0
    $r = Read-Blank $s -HoldMs 200
    Check 'Z4 no error, 100 warnings: ok, 0 errors, 100 warnings' ($r.Ok -and $r.ErrorCount -eq 0 -and $r.WarningCount -eq 100 -and $r.MessageCount -eq 4) (RS $r)
    $s = New-Blank 5 2 0 0 0 0 0; $s.OtherTextReads = 3
    $r = Read-Blank $s
    Check 'Z6 whole readings that differ in a row do not count: read until two in a row are the same' ($r.Ok -and $r.Errors[0].Description -eq 'E row 1' -and $s.RowReads -ge 25) "$(RS $r) reads=$($s.RowReads)"
    $s = New-Blank 0 2 1 0 0 0 0
    $r = Read-Blank $s -Expect -MaxMs 400
    Check 'Z7 the caller knows of errors and there is no Error row: read again until the limit, no result, not 0' (-not $r.Ok -and $r.Reason -eq 'expected-errors-none-read' -and $r.Ms -ge 380 -and -not $r.ErrorsComplete -and $r.ErrorCount -ne 0) (RS $r)
    $o = New-Object TcAutomation.ErrorListComOptions
    $o.SettleMs = 1; $o.MaxMs = 1500; $o.CapMs = 1500; $o.ReserveMs = 0; $o.MaxRowsPerSeverity = 3
    $s = New-Blank 2 5 0 0 0 0 0; $s.CapGrows = $true
    $r = [TcAutomation.BlankFakes]::Read($s, $o)
    Check 'Z10 the first 3 warnings are the same in every reading, but the list behind the row cap keeps growing: not read' ($r.Ok -and $r.ErrorsComplete -and $r.OthersUnfinished -and -not $r.WarningsComplete) "$(RS $r) others=$($r.OthersUnfinished)"
    $s = New-Blank 0 3 2 0 3 2 -1
    $r = Read-Blank $s -Budget 1500
    Check 'Z9 no Error row, warnings never readable: 0 errors stand, warnings not complete, no sum check' ($r.Ok -and $r.ErrorsComplete -and $r.ErrorCount -eq 0 -and $r.OthersUnfinished -and -not $r.WarningsComplete) (RS $r)
    $s = New-Blank 5 2 1 0 0 0 0; $s.ClearedMs = 300
    $r = Read-Blank $s -Expect
    Check 'Z8 the same, the rows come after 300 ms: 5 errors' ($r.Ok -and $r.ErrorCount -eq 5) (RS $r)
    # only the Error view is cleared; the all-on view comes back at the same time as the errors: warnings and messages really 0
    $s = New-Blank 5 0 0 0 0 0 0; $s.ClearedMs = 2147483647
    $r = Read-Blank $s -HoldMs 300 -Budget 250
    Check 'Z5 no time left for the hold: no result, not 0 errors' (-not $r.Ok -and $r.Reason -match '^(timeout|count-unstable)$' -and $r.ErrorCount -ne 0 -and -not $r.ErrorsComplete) (RS $r)

    # --- W: the wait and a busy IDE ---
    function New-Busy([int]$Open, [int]$Flag, [int]$From, [int]$To) { $b = New-Object TcAutomation.BusyState; $b.OpenBusy = $Open; $b.FlagBusy = $Flag; $b.CountBusyFrom = $From; $b.CountBusyTo = $To; $b }
    function Wait-Busy($State, [int]$Max = 4000) {
        $o = New-Object TcAutomation.ErrorListSettleOptions
        $o.PollMs = 20; $o.StableMs = 200; $o.MaxWaitMs = $Max
        [TcAutomation.BlankFakes]::Wait($State, $o)
    }
    function WS($w) { J @{ ok = $w.Ok; reason = $w.Reason; settled = $w.Settled; polls = $w.Polls; ms = $w.WaitedMs; start = $w.StartCount; flags = $w.FlagsRead; busy = (Prop $w 'BusyRetries') } }
    $w = Wait-Busy (New-Busy 0 0 1 3)
    Check 'W1 the first 3 Count calls are rejected (0x80010001): asked again, settled with count 7' ($w.Ok -and $w.Settled -and $w.StartCount -eq 7 -and $w.Polls -gt 1 -and (Prop $w 'BusyRetries') -eq 3) (WS $w)
    $w = Wait-Busy (New-Busy 2 0 0 0)
    Check 'W2 opening the Error List is rejected twice: the same' ($w.Ok -and $w.Settled -and (Prop $w 'BusyRetries') -eq 2) (WS $w)
    $w = Wait-Busy (New-Busy 0 2 0 0)
    Check 'W3 reading the buttons is rejected twice: the buttons are known afterwards' ($w.Ok -and $w.FlagsRead -and $w.FlagsBefore[0]) (WS $w)
    $b = New-Busy 0 0 5 6; $b.HResult = [int]0x8001010A
    $w = Wait-Busy $b
    Check 'W4 rejected in the middle of the wait (0x8001010A): goes on, and the stable time starts again after it' ($w.Ok -and $w.Settled -and (Prop $w 'BusyRetries') -eq 2 -and $w.WaitedMs -ge 270) (WS $w)
    $w = Wait-Busy (New-Busy 0 0 1 2147483647) -Max 500
    Check 'W5 busy for the whole limit: ok = false, com-error, after the limit and not at once' (-not $w.Ok -and $w.Reason -eq 'com-error' -and $w.HResult -eq [int]0x80010001 -and $w.WaitedMs -ge 450 -and $w.WaitedMs -lt 3000) (WS $w)
    $b = New-Busy 0 0 1 2147483647; $b.HResult = [int]0x800706BA
    $w = Wait-Busy $b
    Check 'W6 a dead IDE (0x800706BA) is not asked again' (-not $w.Ok -and $w.Reason -eq 'com-error' -and $b.Counts -eq 1) (WS $w)

    # --- M: the module around the reader ---
    [TcAutomation.ErrorListComReader]::State = New-Blank 3 2 0 1 1 0 -1
    $m = & $mod {
        $realInit = ${function:Initialize-TcErrorListComTypes}; $ms = $script:TcErrorListErrorsMaxMs; $re = $script:TcErrorListRetryMs; $ho = $script:TcErrorListZeroHoldMs; $ob = $script:TcErrorListErrorsObserveMs
        function script:Initialize-TcErrorListComTypes { [CmdletBinding()] param([int]$IdeProcessId) [PSCustomObject]@{ ok = $true; reason = $null } }
        $script:TcDte = [PSCustomObject]@{ Mock = $true }; $script:TcErrorListErrorsMaxMs = 900; $script:TcErrorListRetryMs = 30; $script:TcErrorListZeroHoldMs = 40; $script:TcErrorListErrorsObserveMs = 50
        try { [PSCustomObject]@{ read = (Read-TcErrorListCom -MaxMs 5000); wait = (Wait-TcErrorListSettled) } }
        finally { Set-Item function:script:Initialize-TcErrorListComTypes $realInit; $script:TcDte = $null; $script:TcErrorListErrorsMaxMs = $ms; $script:TcErrorListRetryMs = $re; $script:TcErrorListZeroHoldMs = $ho; $script:TcErrorListErrorsObserveMs = $ob }
    }
    $mo = [TcAutomation.ErrorListComReader]::Options
    Check 'M1 the four settings of the module reach the reader' ($mo.ErrorsMaxMs -eq 900 -and $mo.RetryMs -eq 30 -and $mo.ZeroHoldMs -eq 40 -and $mo.ErrorsObserveMs -eq 50) (J $mo)
    Check 'M2 the numbers of the reader come back (1 of 3 Error rows empty, waited until 900 ms)' (-not $m.read.ok -and $m.read.reason -eq 'blank-error-rows' -and $m.read.blankErrors -eq 1 -and $m.read.blankSeen -eq 1 -and $m.read.blankWaitMs -ge 100) (J $m.read)
    Check 'M3 the wait: busyRetries handed on, a new row without text is category blank (not build, not a log row)' ($m.wait.busyRetries -eq 3 -and $m.wait.newRows[0].category -eq 'blank') (J $m.wait)

    # --- V: what the commands make of it ---
    $sln = Join-Path $stateRoot 'DemoBlank\DemoBlank.sln'
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $sln) -Force
    Set-Content -LiteralPath $sln -Value '' -Encoding ASCII
    $global:Ub = @{ Com = $null; CheckReturns = $true; Lbi = 0; Settle = $null; Uia = $null }
    & $mod {
        param($s)
        $script:TcSolutionPath = $s
        $script:TcIdeProcessId = $PID
        function script:Assert-TcConnection { }
        function script:Get-TcSysManager { [PSCustomObject]@{ Mock = $true } }
        function script:Find-TcIdeModalDialog { $null }
        function script:Get-TcSolutionPlatform { [PSCustomObject]@{ platform = 'TwinCAT OS (x64)'; configuration = 'Release'; projectPlatform = 'TwinCAT OS (x64)'; platformSource = 'ActiveConfig' } }
        function script:Get-TcBuildCoverage {
            @{ configuration = 'Release|TwinCAT OS (x64)'; error = $null; projects = @([PSCustomObject]@{ name = 'plc'; uniqueName = 'D\plc\plc.plcproj'; configuration = 'Release'; platform = 'TwinCAT OS (x64)'; shouldBuild = $true; status = 'pending' }) }
        }
        function script:Get-TcPlcProjectList { @([PSCustomObject]@{ name = 'plc'; nodePath = 'TIPC^plc'; projectPath = 'TIPC^plc^plc Project'; adsPort = 851; disabled = $false; projectFile = $null }) }
        function script:Get-TcBuildOutputPane {
            [CmdletBinding()] param($Dte)
            [PSCustomObject]@{ status = 'read'; name = 'Build'; guid = '{1BD8A850-02D1-11D1-BEE7-00A0C913D1F8}'; index = 1; matchedBy = 'guid'; text = $(if ($global:Ub.Pane) { $global:Ub.Pane } else { "Generate code...`r`nBuild complete -- 0 errors, 0 warnings : ready for download" }); panes = @(); error = $null }
        }
        function script:Invoke-TcComRetry { param([int]$MaxRetries, [string]$OperationName, [int]$TimeoutSec, [scriptblock]$ScriptBlock) & $ScriptBlock }
        function script:Get-TcErrorListRowCount { 10 }
        function script:Wait-TcErrorListSettled { $global:Ub.Settle }
        function script:Initialize-TcErrorListComTypes { [CmdletBinding()] param([int]$IdeProcessId) [PSCustomObject]@{ ok = $true; reason = $null } }
        function script:Read-TcErrorListCom {
            [CmdletBinding()] param([int]$MaxMs, [int]$CapMs, [bool]$FetchWarnings = $true, [bool]$FetchMessages = $true, [bool]$ReadLevel = $true, [int]$MaxRowsPerSeverity = 0, [bool]$ConfirmErrors = $false, [int]$ConfirmMinMs = 0, [bool]$ConfirmAlways = $false)
            if ($null -ne $global:Ub.Expected) { $global:Ub.Expected += [bool]$script:TcErrorListErrorsExpected }
            $global:Ub.Com
        }
        function script:Resolve-TcPlcProjectSpec { [CmdletBinding()] param($SysManager, $PlcProjectPath) [PSCustomObject]@{ Result = $null; PlcProjectPath = 'TIPC^plc^plc Project' } }
        function script:Resolve-TcTreeItem { [CmdletBinding()] param($SysManager, $Path, $Data, $ParameterName) $o = New-Object PSObject; $o | Add-Member ScriptMethod CheckAllObjects { $global:Ub.CheckReturns }; [PSCustomObject]@{ Result = $null; Item = $o } }
        function script:Find-TcUnloadedPlcObject { [CmdletBinding()] param($Item, $Path) [PSCustomObject]@{ unloaded = @(); complete = $true; reason = $null; nodes = 3; sec = 0.1; maxSec = 10; unreadable = 0 } }
        function script:Initialize-TcUiaScanTypes { [CmdletBinding()] param([int]$TimeoutSec) $true }
        function script:Invoke-TcUiaScan { [CmdletBinding()] param([scriptblock]$Script, [object[]]$Arguments, [int]$TimeoutSec, [ref]$TimedOut, [ref]$ErrorOut) $global:Ub.Uia }
        $sb = [PSCustomObject]@{ Polls = 0 }
        $sb | Add-Member -MemberType ScriptMethod -Name Build -Value { param($wait) $this.Polls = 0 }
        $sb | Add-Member -MemberType ScriptProperty -Name BuildState -Value { $this.Polls++; if ($this.Polls -le 1) { 2 } else { 3 } }
        $sb | Add-Member -MemberType ScriptProperty -Name LastBuildInfo -Value { $global:Ub.Lbi }
        $script:TcDte = [PSCustomObject]@{ Version = '17.0'; Solution = [PSCustomObject]@{ SolutionBuild = $sb } }
    } $sln
    function Row([string]$Desc, [string]$File = 'C:\p\MAIN.TcPOU (Impl)', [int]$Line = 45) { [PSCustomObject]@{ Level = 2; Description = $Desc; FileName = $File; Line = $Line; Column = 1; Project = $(if ($Desc -eq '') { '' } else { 'A\plc\plc.plcproj' }) } }
    function Blanks([int]$N) { @(1..$N | ForEach-Object { Row '' '' 0 }) }
    function LogRows([int]$N) { @(1..$N | ForEach-Object { Row "'PlcTask' (350): | cycle $_" '' 0 }) }
    # -Reader: what the reader reports after it gave up on empty Error rows; else a read that is ok and has the empty rows in it
    function Set-Com($Errors, $Warnings = @(), [switch]$Reader, [switch]$Confirmed) {
        $be = @($Errors | Where-Object { $_.Description -eq '' }).Count; $bw = @($Warnings | Where-Object { $_.Description -eq '' }).Count
        $global:Ub.Com = [PSCustomObject]@{
            ok = -not $Reader; reason = $(if ($Reader) { 'blank-error-rows' } else { '' }); error = ''; caption = 'Error List'; allCount = (@($Errors).Count + @($Warnings).Count)
            errorCount = @($Errors).Count; warningCount = $(if ($Reader) { -1 } else { @($Warnings).Count }); messageCount = $(if ($Reader) { -1 } else { 0 })
            partial = [bool]$Reader; errorsComplete = -not $Reader; warningsComplete = (-not $Reader -and $bw -eq 0); messagesComplete = -not $Reader; errorsConfirmed = [bool]$Confirmed; warningsChanged = $false
            flagsRestored = $true; flagsChanged = $true; flagsBefore = @($true, $true, $true); ms = 3; budgetMs = 100; timing = ''; stage = 'errors'; stages = @()
            blankErrors = $be; blankWarnings = $bw; blankMessages = 0; blankSeen = ($be + $bw); blankWaitMs = 10000
            errors = @($Errors); warnings = @($Warnings); messages = @()
        }
    }
    $settled = [PSCustomObject]@{ ok = $true; skipped = $false; settled = $true; reason = ''; error = ''; startCount = 10; endCount = 10; polls = 6; waitedMs = 5000; counts = '10'; decreased = $false; flagsBefore = [PSCustomObject]@{ errors = $true; warnings = $true; messages = $true }; newRows = @() }
    $grew = $settled.PSObject.Copy(); $grew.settled = $false; $grew.endCount = 60; $grew.waitedMs = 30000; $grew.counts = '10,40,60'
    $global:Ub.Settle = $settled

    foreach ($shape in 'reader gave up', 'rows handed on') {
        $rd = ($shape -eq 'reader gave up')
        # as measured (1-rsf-1.json): CheckAllObjects False, 4 rows with text, 481 empty
        $global:Ub.CheckReturns = $false
        Set-Com (@(1..4 | ForEach-Object { Row "Identifier 'x$_' not defined" }) + (Blanks 481)) -Reader:$rd
        $c = Test-TcPlcProject
        Check "V1 Check returned False, 481 of 485 Error rows empty ($shape): CHECK_FAILED, errors is null (not 4), errorListError ERRORLIST_UNVERIFIED" ($c.error.code -eq 'CHECK_FAILED' -and $c.data.passed -eq $false -and $null -eq $c.data.errors -and $c.data.errorListError -eq 'ERRORLIST_UNVERIFIED') (J $c.data)
        Check "V1 no empty row in staleErrorItems ($shape), the number is in errorListBlankRows" (@($c.data.staleErrorItems | Where-Object { [string]::IsNullOrWhiteSpace($_.description) }).Count -eq 0 -and (Prop $c.data 'errorListBlankRows').errors -eq 481 -and [string]$c.data.errorListFallbackReason -match '^blank-error-rows: 481 of 485') (J $c.data)
        $global:Ub.CheckReturns = $true
        Set-Com (Blanks 2) -Reader:$rd
        $c = Test-TcPlcProject
        Check "V2 Check returned True, 2 Error rows empty ($shape): not verified (passed null, codeVerified null, CODE_NOT_VERIFIED)" ($null -eq $c.data.passed -and $null -eq $c.data.codeVerified -and @($c.data.warningCodes) -contains 'CODE_NOT_VERIFIED' -and $null -eq $c.data.errors) (J $c.data)
        Check "V2 the text names the empty rows ($shape)" ((J $c.data) -match 'Reason: blank-error-rows: 2 of 2') (J $c.data)

        Set-Com ((LogRows 7) + (Blanks 2)) -Reader:$rd
        $b = Build-TcProject -WarningAction SilentlyContinue
        Check "V3 Build with LastBuildInfo 0, 7 log rows and 2 empty Error rows ($shape): codeVerified null, completeBuild false, CODE_NOT_VERIFIED" ($null -eq $b.data.codeVerified -and $b.data.completeBuild -eq $false -and @($b.data.warningCodes) -contains 'CODE_NOT_VERIFIED' -and $b.data.errorListError -eq 'ERRORLIST_UNVERIFIED') (J $b.data)
        Check "V3 errors is null, not the number of failed projects and not the rows that had text ($shape); 2 in errorListBlankRows" ($null -ne $b.data.PSObject.Properties['errors'] -and $null -eq $b.data.errors -and (Prop $b.data 'errorListBlankRows').errors -eq 2) (J $b.data)

        # the read that may stand for a list that never settled: log rows only, and empty ones
        $global:Ub.Settle = $grew
        Set-Com ((LogRows 7) + (Blanks 2)) -Reader:$rd -Confirmed
        $b = Build-TcProject -WarningAction SilentlyContinue
        Check "V4 the list never settled, only log rows and 2 empty Error rows ($shape): an empty row is no log row, ERRORLIST_NOT_SETTLED" (-not $b.success -and $b.error.code -eq 'ERRORLIST_NOT_SETTLED' -and $b.data.completeBuild -eq $false -and $null -eq $b.data.codeVerified -and [string]$b.data.errorListFallbackReason -match '^blank-error-rows') (J $b)
        Set-Com (LogRows 7) -Confirmed
        $b = Build-TcProject -WarningAction SilentlyContinue
        Check 'V4b the same without empty rows is still accepted' ($b.success -and $b.data.completeBuild -eq $true) (J $b)
        $global:Ub.Settle = $settled

        Set-Com @((Row 'real error'), (Row '' '' 0)) -Reader:$rd
        $g = Get-TcBuildErrors
        Check "V5 GetBuildErrors ($shape): ERRORLIST_UNVERIFIED (the build pane does not stand in), the rows with text only, partial" (-not $g.success -and $g.error.code -eq 'ERRORLIST_UNVERIFIED' -and @($g.data.errors).Count -eq 1 -and $g.data.partial -eq $true -and $g.data.comRead.blankRows.errors -eq 1 -and $g.error.hint -match 'GetBuildErrors') (J $g)
    }
    # warnings only
    Set-Com @() (@(1..76 | ForEach-Object { Row "unused x$_" }) + (Blanks 24))
    $global:Ub.CheckReturns = $true
    $c = Test-TcPlcProject
    Check 'V6 Check returned True, 24 of 100 warnings empty: passed true, WARNINGS_INCOMPLETE in the text, 76 warningItems, 24 in errorListBlankRows' ($c.data.passed -eq $true -and (@($c.data.warningTexts) -join ' ') -match 'WARNINGS_INCOMPLETE' -and @($c.data.warningItems).Count -eq 76 -and (Prop $c.data 'errorListBlankRows').warnings -eq 24) (J $c.data)
    $b = Build-TcProject -WarningAction SilentlyContinue
    Check 'V6 Build: completeBuild true, WARNINGS_INCOMPLETE with the number, warnings = 100 (the full count)' ($b.data.completeBuild -eq $true -and @($b.data.warningCodes) -contains 'WARNINGS_INCOMPLETE' -and [string]$b.data.warningsIncompleteReason -match '24 of 100' -and @($b.data.warningItems).Count -eq 76 -and $b.data.warnings -eq 100 -and (Prop $b.data 'errorListBlankRows').warnings -eq 24) (J $b.data)
    # nothing left empty, but rows were empty for a while: said, no other effect
    Set-Com @((Row 'x')); $global:Ub.Com.blankSeen = 481; $global:Ub.Com.blankWaitMs = 1234; $global:Ub.CheckReturns = $false
    $c = Test-TcPlcProject
    Check 'V7 empty rows that were read in the end: errors counted as always, errorListBlankRows has seen 481 and the wait' ($c.data.errors -eq 1 -and (Prop $c.data 'errorListBlankRows').seen -eq 481 -and (Prop $c.data 'errorListBlankRows').waitedMs -eq 1234 -and (Prop $c.data 'errorListBlankRows').errors -eq 0) (J $c.data)
    Set-Com @((Row 'x'))
    $c = Test-TcPlcProject
    Check 'V7b no empty row ever: no errorListBlankRows' ($null -eq $c.data.PSObject.Properties['errorListBlankRows'] -and $c.data.errors -eq 1) (J $c.data)
    # rows from any source: an empty Error row in the result of Get-TcBuildErrors is not handed on as stale
    $sum = & $mod {
        $real = ${function:Get-TcBuildErrors}
        function script:Get-TcBuildErrors {
            [CmdletBinding()] param([switch]$IncludeWarnings, [int]$TimeoutSec = 30, [ValidateSet('COM', 'Auto', 'UIA')][string]$Source = 'COM')
            $mk = { param($d, $f) [PSCustomObject]@{ severity = 'Error'; code = $null; description = $d; project = $null; file = $f; line = 0; column = $null } }
            New-TcResult -Success $true -Data ([PSCustomObject]@{ counts = [PSCustomObject]@{ errors = 2; warnings = 0; messages = 0 }; errors = @((& $mk 'real' 'A.TcPOU'), (& $mk '' $null)); warnings = @(); truncated = $false; source = 'ErrorList(UIA)' })
        }
        try { Get-TcErrorListSummary -Source UIA } finally { Set-Item function:script:Get-TcBuildErrors $real }
    }
    Check 'V8 Get-TcErrorListSummary with an empty Error row from another source: errorListError set, the row is not in errorItems' ($sum.errorListError -eq 'ERRORLIST_UNVERIFIED' -and @($sum.errorItems).Count -eq 1) (J $sum)
    $v = & $mod { @($script:TcErrorListErrorsMaxMs, $script:TcErrorListRetryMs, $script:TcErrorListZeroHoldMs, $script:TcBuildErrorListReadTimeoutSec, $script:TcErrorListErrorsObserveMs, $script:TcErrorListAllCatchUpMs) }
    Check 'V9 the limit of the Error rows is 60 s, the whole read has more than that, a list without rows is watched for longer than 0.7 s' ($v[0] -eq 60000 -and $v[3] * 1000 * 5 / 6 -ge 60000 -and $v[2] -gt 700) (J $v)
    Check 'V9b round 5: the Error rows are watched 15 s after their first result (longer than the 7.0 s a load row was missing), inside the 60 s' ($v[4] -eq 15000 -and $v[4] -gt 2 * 7000 -and $v[4] -lt $v[0]) (J $v)
    Check 'V9c round 6: a stale all-on Count is counted again for 20 s (longer than the 17.5 s it was measured standing)' ($v[5] -eq 20000 -and $v[5] -gt 17500) (J $v)

    # the caller knows there are errors, the list showed none: never 0 errors
    Set-Com @(); $global:Ub.Com.ok = $false; $global:Ub.Com.reason = 'expected-errors-none-read'; $global:Ub.Com.errorsComplete = $false; $global:Ub.Com.errorCount = -1
    $global:Ub.CheckReturns = $false; $global:Ub.Expected = @()
    $c = Test-TcPlcProject
    Check 'V10 Check returned False and no Error row came: CHECK_FAILED, errors null, ERRORLIST_UNVERIFIED' ($c.error.code -eq 'CHECK_FAILED' -and $null -eq $c.data.errors -and $c.data.errorListError -eq 'ERRORLIST_UNVERIFIED' -and [string]$c.data.errorListFallbackReason -match '^expected-errors-none-read') (J $c.data)
    Check 'V10 the reader was told (Check returned False)' (@($global:Ub.Expected)[-1] -eq $true) (J $global:Ub.Expected)
    $global:Ub.CheckReturns = $true; $null = Test-TcPlcProject
    Check 'V10 and not told when Check returned True' (@($global:Ub.Expected)[-1] -eq $false) (J $global:Ub.Expected)
    $global:Ub.Pane = "Generate code...`r`nBuild complete -- 2 errors, 0 warnings : no download possible"
    $b = Build-TcProject -WarningAction SilentlyContinue
    Check 'V11 the build summary says 2 errors and no Error row came: the reader was told, not verified, errors is not 0' (@($global:Ub.Expected)[-1] -eq $true -and $b.data.completeBuild -ne $true -and $b.data.codeVerified -ne $true -and -not ($null -ne $b.data.errors -and $b.data.errors -eq 0)) (J $b)
    $global:Ub.Pane = $null
    # The time was over before the warnings / messages were read (othersUnfinished), or the three views do not add up to the all-on count (40 rows
    # all on, 0 + 3 read). Only the Error view decides Build / Check / GetBuildErrors (re #345, owner decision after round 12): the Error rows were
    # read whole (two readings in a row the same, 15 s watched), so this only marks the warnings / messages incomplete (WARNINGS_INCOMPLETE).
    # A Build still needs its end summary (build-summary-missing): that is a rule of the Error rows, not of the sum.
    foreach ($known in $true, $false) {
        Set-Com @() (@(1..3 | ForEach-Object { Row "unused x$_" })); $global:Ub.Com.warningsComplete = $false; $global:Ub.Com.messageCount = -1; $global:Ub.Com.messagesComplete = $false; $global:Ub.Com.allCount = 40
        $global:Ub.Com | Add-Member othersUnfinished $known
        $c = Test-TcPlcProject
        $global:Ub.Pane = "Generate code...`r`n========== Build: 1 succeeded =========="   # no 'Build complete -- N errors' line
        $b = Build-TcProject -WarningAction SilentlyContinue
        $global:Ub.Pane = $null
        if ($known) {
            Check 'V12 warnings not read in time, 0 Error rows read whole: Check passed true, WARNINGS_INCOMPLETE in the text (test 4)' ($c.data.passed -eq $true -and (@($c.data.warningTexts) -join ' ') -match 'WARNINGS_INCOMPLETE' -and [string]$c.data.errorListFallbackReason -notmatch '^others-unfinished') (J $c.data)
            Check 'V12 Build without a build summary: not verified, completeBuild false (build-summary-missing, an Error rule)' ($b.data.completeBuild -ne $true -and $b.data.codeVerified -ne $true) (J @{ cb = $b.data.completeBuild; cv = $b.data.codeVerified; by = $b.data.decidedBy; src = $b.data.errorListSource; err = $b.data.errorListError; fb = $b.data.errorListFallbackReason; codes = $b.data.warningCodes })
            $global:Ub.Pane = "Generate code...`r`nBuild complete -- 0 errors, 0 warnings : Ready for download"
            $b = Build-TcProject -WarningAction SilentlyContinue
            $global:Ub.Pane = $null
            Check 'V12c Build whose summary says 0 errors, 0 Error rows read whole: completeBuild true, WARNINGS_INCOMPLETE' ($b.data.completeBuild -eq $true -and @($b.data.warningCodes) -contains 'WARNINGS_INCOMPLETE') (J $b.data)
        }
        else { Check 'V12b the same numbers as a plain mismatch: Check passed true, WARNINGS_INCOMPLETE (test 1)' ($c.data.passed -eq $true -and (@($c.data.warningTexts) -join ' ') -match 'WARNINGS_INCOMPLETE') (J $c.data) }
    }

    Set-Com @() @(); $global:Ub.Com.warningsComplete = $false; $global:Ub.Com.messagesComplete = $false; $global:Ub.Com.warningCount = -1; $global:Ub.Com.messageCount = -1; $global:Ub.Com.allCount = 40
    $global:Ub.Com | Add-Member othersUnfinished $true
    $c = Test-TcPlcProject
    $global:Ub.Pane = "Generate code...`r`n========== Build: 1 succeeded =========="
    $b = Build-TcProject -WarningAction SilentlyContinue
    $global:Ub.Pane = $null
    Check 'V13 the warnings were not reached at all: Check passed true with WARNINGS_INCOMPLETE; Build without a summary still not complete' ($c.data.passed -eq $true -and (@($c.data.warningTexts) -join ' ') -match 'WARNINGS_INCOMPLETE' -and $b.data.completeBuild -ne $true) "$(J $c.data) $(J $b.data)"

    # --- N: only the Error view decides (re #345, owner decision after round 12) ---
    # N1 (test 1): Check returned False, 2 Error rows read whole, the sum does not fit: the errors are reported, the warnings marked
    Set-Com @((Row 'C0046: x unknown'), (Row 'C0018: y' 'C:\p\MAIN.TcPOU (Impl)' 50)) (@(1..3 | ForEach-Object { Row "unused n$_" })); $global:Ub.Com.allCount = 2
    $global:Ub.CheckReturns = $false
    $c = Test-TcPlcProject
    Check 'N1 Check False, 2 Error rows, sum 5 against all-on 2: passed false, errors 2, WARNINGS_INCOMPLETE, not unverified' ($c.data.passed -eq $false -and $c.data.errors -eq 2 -and (@($c.data.warningTexts) -join ' ') -match 'WARNINGS_INCOMPLETE' -and $null -eq $c.data.errorListError) (J $c.data)
    $global:Ub.CheckReturns = $true
    # N2 (test 2): the build summary says 0 errors, 1 runtime Error row was read, the sum does not fit: complete build, WARNINGS_INCOMPLETE
    Set-Com (LogRows 1) (@(1..3 | ForEach-Object { Row "unused n$_" })); $global:Ub.Com.allCount = 9
    $global:Ub.Pane = "Generate code...`r`nBuild complete -- 0 errors, 3 warnings : Ready for download"
    $b = Build-TcProject -WarningAction SilentlyContinue
    $global:Ub.Pane = $null
    Check 'N2 Build: summary 0 errors, 1 runtime Error row, sum 4 against 9: completeBuild true, WARNINGS_INCOMPLETE' ($b.data.completeBuild -eq $true -and @($b.data.warningCodes) -contains 'WARNINGS_INCOMPLETE' -and $b.data.warningsIncomplete -eq $true) (J $b.data)
    # N3 (test 3): the same with an Error row without text: still not verified
    Set-Com (@(LogRows 1) + @(Blanks 1)) (@(1..3 | ForEach-Object { Row "unused n$_" })); $global:Ub.Com.allCount = 9
    $global:Ub.Pane = "Generate code...`r`nBuild complete -- 0 errors, 3 warnings : Ready for download"
    $b = Build-TcProject -WarningAction SilentlyContinue
    $global:Ub.Pane = $null
    Check 'N3 Build: the same with 1 Error row without text: not complete, blank-error-rows' ($b.data.completeBuild -ne $true -and [string]$b.data.errorListFallbackReason -match '^blank-error-rows') (J $b.data)
    # N4 (test 4): warnings not read in time, Check returned False with 1 Error row: passed false, the row reported, WARNINGS_INCOMPLETE
    Set-Com @((Row 'C0046: x unknown')) @(); $global:Ub.Com.warningsComplete = $false; $global:Ub.Com.warningCount = -1; $global:Ub.Com.messagesComplete = $false; $global:Ub.Com.messageCount = -1; $global:Ub.Com.allCount = 40
    $global:Ub.Com | Add-Member othersUnfinished $true
    $global:Ub.CheckReturns = $false
    $c = Test-TcPlcProject
    $global:Ub.CheckReturns = $true
    Check 'N4 Check False, others-unfinished, 1 Error row: passed false, errors 1, WARNINGS_INCOMPLETE' ($c.data.passed -eq $false -and $c.data.errors -eq 1 -and (@($c.data.warningTexts) -join ' ') -match 'WARNINGS_INCOMPLETE') (J $c.data)
    # N5 (test 5): GetBuildErrors by itself, the sum does not fit: success with the Error rows, data.warningsIncomplete
    Set-Com @((Row 'C0046: x unknown')) (@(1..3 | ForEach-Object { Row "unused n$_" })); $global:Ub.Com.allCount = 2
    $g = Get-TcBuildErrors
    Check 'N5 GetBuildErrors, sum 4 against all-on 2: success, 1 error, data.warningsIncomplete with the isolation text' ($g.success -and @($g.data.errors).Count -eq 1 -and $g.data.warningsIncomplete -eq $true -and [string]$g.data.warningsIncompleteReason -match '^severity-isolation-mismatch') (J $g)
    # N6 (test 6): the summary says 2 errors, 1 Error row read, the sum does not fit: fewer-errors-than-build-summary, not verified
    Set-Com @((Row 'C0046: x unknown')) (@(1..3 | ForEach-Object { Row "unused n$_" })); $global:Ub.Com.allCount = 2
    $global:Ub.Pane = "Generate code...`r`nBuild complete -- 2 errors, 3 warnings : no download possible"
    $b = Build-TcProject -WarningAction SilentlyContinue
    $global:Ub.Pane = $null
    Check 'N6 Build: summary 2 errors, 1 Error row read: not complete, fewer-errors-than-build-summary' ($b.data.completeBuild -ne $true -and $b.data.codeVerified -ne $true -and [string]$b.data.errorListFallbackReason -match '^fewer-errors-than-build-summary') (J $b.data)

    # --- U: the UI Automation scan ---
    function Set-Uia($Rows, $ErrTotal, [int]$Junk = 0) {
        $global:Ub.Uia = [PSCustomObject]@{ Found = $true; Rows = @($Rows); Truncated = $false; ToggleUsed = $true; Notes = @(); Headers = @(); JunkRows = $Junk
            Counts = [PSCustomObject]@{ errors = $ErrTotal; warnings = 0; messages = 0 }; Scope = [PSCustomObject]@{ before = 'Entire Solution'; after = 'Entire Solution'; entire = $true; switched = $false }; CountsTotalForm = $true }
    }
    function URow([string]$D) { [PSCustomObject]@{ severity = 'Error'; description = $D; project = $null; file = $null; line = $null; column = $null; code = $null } }
    Set-Uia @((URow 'a'), (URow '')) 2
    $g = Get-TcBuildErrors -Source UIA
    Check 'U1 an empty row of the scan is not counted as read: ERRORLIST_INCOMPLETE, 1 of 2' ($g.error.code -eq 'ERRORLIST_INCOMPLETE' -and @($g.data.errors).Count -eq 1 -and $g.data.missingRows[0].read -eq 1) (J $g)
    Set-Uia @((URow 'a')) $null 3
    $g = Get-TcBuildErrors -Source UIA
    Check 'U2 the scan dropped empty rows and the Errors total is not readable: ERRORLIST_INCOMPLETE, errorsTotalUnknown' ($g.error.code -eq 'ERRORLIST_INCOMPLETE' -and $g.data.errorsTotalUnknown -eq $true) (J $g)
    Set-Uia @((URow 'a'), (URow 'b')) 2 3
    $g = Get-TcBuildErrors -Source UIA
    Check 'U3 rows that were empty in an earlier pass, and the total matches now: success' ($g.success -and @($g.data.errors).Count -eq 2) (J $g)
    Set-Uia @((URow 'a')) $null
    $g = Get-TcBuildErrors -Source UIA
    Check 'U4 no empty rows, total not readable: as before' ($g.success) (J $g)
}
finally {
    if ((Test-Path -LiteralPath $stateRoot) -and ((Split-Path -Leaf $stateRoot) -like 'tcauto-unit-blank345-*')) { Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
"failed: $fail"
exit $fail
