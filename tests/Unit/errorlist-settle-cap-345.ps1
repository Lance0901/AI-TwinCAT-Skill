# Unit: after a build the Error List is read only when its row count stands still, and at most 500 rows per severity (re #345, re #340).
# No IDE / runtime: ErrorListComCore.cs is compiled alone and driven with a FAKE source; the PowerShell side (Get-TcErrorListViaCom,
# Get-TcBuildErrors, Build-TcProject) runs with the DTE / reader mocked in the module scope.
#   A  WaitSettled (C#): the count grows to the limit -> not settled, with the first new rows; the count stops growing from the k-th read
#      on -> settled after the stable time, no row read; no window -> skipped; a COM error -> Ok = false
#   B  row cap (C#): 3 cases of the cap (both capped / only warnings capped / nothing capped), the full counts stay, the sum check holds;
#      a row that arrives during the row read (without the #343 handling): retried once, or count-unstable
#   S  time per stage (C#): a long list (2000 rows) and a timeout in every stage (all-count / errors / warnings / messages): ErrorListComResult.Stages
#      says which stage took the time, with which count, and how often the rows were read again. The delays are made up [inferred, not measured]; what was
#      measured on a real IDE (2026-12-01, VS2022 + XAE 4026, 845 rows, #348): 10.8 / 22.3 ms per row, 3 passes over the warning rows
#   C  Get-TcErrorListViaCom: a failed read returns its timing (comRead) with and without rows; the cap reaches the reader and is reported
#   D  Get-TcBuildErrors: the failed COM read carries data.comRead
#   G  a PLC that keeps writing log rows (C#): when the three severities do not add up the all-on count is read again (a list that only grew and now
#      fits is accepted), else, for a build, the Error rows are read a second time. Every case has its counterpart with an error row that was missed
#   H  the verdict of that read (PowerShell): Error rows read twice are accepted only when the build summary does not know more errors than rows with a file
#   E  Build-TcProject: ERRORLIST_NOT_SETTLED; the read gets the 60 s limit and the 500 row cap; the three cap verdicts
#      (compile error read -> BUILD_FAILED, 500 runtime log Error rows -> ERRORLIST_TRUNCATED, only warnings capped -> codeVerified as before)
#   powershell.exe -NoProfile -File tests/Unit/errorlist-settle-cap-345.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
$stateRoot = Join-Path $env:TEMP ("tcauto-unit-345-{0}" -f [guid]::NewGuid().ToString('N'))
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

# ---------------------------------------------------------------- the C# core with a fake source
$fake = @'

namespace TcAutomation
{
    // Scripted Error List. Count grows by Step per Count() call for GrowCalls calls (a PLC that keeps writing log rows), then stands still.
    public sealed class SeqState
    {
        public int Start = 10;
        public int Step = 1;
        public int GrowCalls = int.MaxValue;
        public bool Exists = true;
        public int CountCalls;
        public int RowCalls;
        public bool ThrowOnCount;
        public int[] Script;              // review of PR #362: when set, the n-th Count returns Script[n - 1] (the last one again after the end)
        public int FirstCountDelayMs;     // the first Count takes this long (a slow IDE right after the build)
    }

    sealed class SeqSource : IErrorListSource
    {
        readonly SeqState st;
        public SeqSource(SeqState s) { st = s; }
        public bool Open(out string caption) { caption = "Error List"; return st.Exists; }
        public bool Create(out string caption) { caption = "Error List"; return false; }
        public bool RestoreHidden() { return true; }
        public bool GetFlag(int i) { return true; }
        public void SetFlag(int i, bool v) { }
        public int Count()
        {
            st.CountCalls++;
            if (st.ThrowOnCount) throw new System.Runtime.InteropServices.COMException("busy", unchecked((int)0x80010001));
            if (st.CountCalls == 1 && st.FirstCountDelayMs > 0) System.Threading.Thread.Sleep(st.FirstCountDelayMs);
            if (st.Script != null) return st.Script[System.Math.Min(st.CountCalls, st.Script.Length) - 1];
            return st.Start + st.Step * System.Math.Min(st.CountCalls - 1, st.GrowCalls);
        }
        public ErrorListComRow RowAt(int i, bool withLevel)
        {
            st.RowCalls++;
            var r = new ErrorListComRow(); r.Description = "'PlcTask' (350): | log row " + i; r.Level = 2; r.Line = 0; return r;
        }
        public void Dispose() { }
    }

    // Error / warning / message rows per flag, like the real list; Insert*: a new error row arrives while the rows are read.
    public sealed class RowsState
    {
        public bool[] Flags = new bool[] { true, true, true };
        public System.Collections.Generic.List<string> Errs = new System.Collections.Generic.List<string>();
        public System.Collections.Generic.List<string> Warns = new System.Collections.Generic.List<string>();
        public int InsertAtRowCall;       // > 0: a new error row is added at this RowAt call (and every InsertEvery calls after it)
        public int InsertEvery;           // 0 = once
        public int InsertedRows;
        public bool InsertWarnings;       // the rows that arrive are warnings (PLC log), not errors
        public int RowCalls;
        public int Messages;              // message rows (only counted by the read after a build)
        public int RowDelayMs;            // every row read takes this long
        public int SlowView = -1;         // Count is slow while this view is shown: 0 / 1 / 2 = only errors / warnings / messages, 3 = all on
        public int CountDelayMs;
        public int EveryCountDelayMs;     // every Count / every flag write takes this long
        public int FlagDelayMs;
        public string Enter = "";         // "3:W,5:E": a warning / an error row arrives when the 3rd / 5th view (a button change, or the first one) is first counted
        public int Views;                 // how many views were counted so far
        public string ViewLog = "";       // the views in order: A = all on, E / W / M = one severity
        public int HideErrorViews;        // the first n 'only errors' views miss the last HideRows error rows (the IDE has not filtered to the end)
        public int HideRows = 1;
        public int HideErrorMs;           // every 'only errors' view misses them for this long, counted from its first Count (the list is filtered then)
        public int ErrorAtCount;          // an error row arrives just before this Count call
        public int CountCalls;
        public int LagCounts;             // after a button change this many Counts (and the rows) are still those of the view before
        public int AllShort;              // this many Counts of the all-on view say one row less (a list that lags: the sum check fails)
    }

    sealed class RowsSource : IErrorListSource
    {
        readonly RowsState st;
        System.Collections.Generic.List<string> shown = new System.Collections.Generic.List<string>();
        int lastView = -1, errorViews, lagLeft;
        System.Diagnostics.Stopwatch viewClock = new System.Diagnostics.Stopwatch();
        public RowsSource(RowsState s) { st = s; }
        public bool Open(out string caption) { caption = "Error List"; return true; }
        public bool Create(out string caption) { caption = "Error List"; return true; }
        public bool RestoreHidden() { return true; }
        public bool GetFlag(int i) { return st.Flags[i]; }
        public void SetFlag(int i, bool v) { if (st.FlagDelayMs > 0) System.Threading.Thread.Sleep(st.FlagDelayMs); st.Flags[i] = v; }
        System.Collections.Generic.List<string> Current()
        {
            var l = new System.Collections.Generic.List<string>();
            if (st.Flags[0]) foreach (var e in st.Errs) l.Add("E:" + e);
            if (st.Flags[1]) foreach (var w in st.Warns) l.Add("W:" + w);
            if (st.Flags[2]) for (int m = 1; m <= st.Messages; m++) l.Add("M:m" + m);
            return l;
        }
        int View()
        {
            if (st.Flags[0] && st.Flags[1] && st.Flags[2]) return 3;
            return st.Flags[0] ? 0 : st.Flags[1] ? 1 : 2;
        }
        public int Count()
        {
            if (st.CountDelayMs > 0 && st.SlowView == View()) System.Threading.Thread.Sleep(st.CountDelayMs);
            if (st.EveryCountDelayMs > 0) System.Threading.Thread.Sleep(st.EveryCountDelayMs);
            if (++st.CountCalls == st.ErrorAtCount) st.Errs.Add("late");
            if (View() != lastView)
            {
                viewClock.Restart();
                bool first = lastView < 0;
                lastView = View(); st.Views++; st.ViewLog += "EWMA"[lastView];
                if (lastView == 0) errorViews++;
                lagLeft = first ? 0 : st.LagCounts;
                foreach (var x in st.Enter.Split(new char[] { ',' }, System.StringSplitOptions.RemoveEmptyEntries))
                    if (x == st.Views + ":C") { st.Errs.Clear(); st.Warns.Clear(); }                            // C: the list is cleared
                    else if (x == st.Views + ":X") { st.Errs.RemoveAt(0); st.Errs.Add("replaced"); }            // X: another error row, same number
                    else if (x.StartsWith(st.Views + ":")) { st.InsertedRows++; (x.EndsWith("W") ? st.Warns : st.Errs).Add("inserted " + st.InsertedRows); }
            }
            if (lagLeft > 0) { lagLeft--; return shown.Count; }
            shown = Current();
            if (lastView == 0 && (errorViews <= st.HideErrorViews || viewClock.ElapsedMilliseconds < st.HideErrorMs))
                for (int h = 0; h < st.HideRows && shown.Count > 0; h++) shown.RemoveAt(shown.Count - 1);
            if (st.AllShort > 0 && View() == 3) { st.AllShort--; return shown.Count - 1; }
            return shown.Count;
        }
        public ErrorListComRow RowAt(int i, bool withLevel)
        {
            st.RowCalls++;
            if (st.RowDelayMs > 0) System.Threading.Thread.Sleep(st.RowDelayMs);
            if (st.InsertAtRowCall > 0 && st.RowCalls >= st.InsertAtRowCall && (st.InsertEvery > 0 ? (st.RowCalls - st.InsertAtRowCall) % st.InsertEvery == 0 : st.RowCalls == st.InsertAtRowCall))
            {
                st.InsertedRows++;
                (st.InsertWarnings ? st.Warns : st.Errs).Add("inserted " + st.InsertedRows);
            }
            var r = new ErrorListComRow(); r.Description = shown[i - 1]; r.Level = 2; r.Line = 1; return r;
        }
        public void Dispose() { }
    }

    public static class Fakes
    {
        public static SeqState Seq = new SeqState();
        public static RowsState Rows = new RowsState();
        public static ErrorListSettleResult Wait(ErrorListSettleOptions o)
        {
            using (var s = new SeqSource(Seq)) return ErrorListComCore.WaitSettled(s, o);
        }
        public static ErrorListComResult Read(ErrorListComOptions o)
        {
            using (var s = new RowsSource(Rows)) return ErrorListComCore.Run(s, o, null);
        }
    }
}
'@
$core = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\Private\ErrorListComCore.cs'))
Add-Type -TypeDefinition ($core + $fake) -ErrorAction Stop

function New-WaitOptions([int]$Poll = 20, [int]$Stable = 200, [int]$Max = 800, [int]$Sample = 5) {
    $o = New-Object TcAutomation.ErrorListSettleOptions
    $o.PollMs = $Poll; $o.StableMs = $Stable; $o.MaxWaitMs = $Max; $o.SampleRows = $Sample
    $o
}
function New-ReadOptions([int]$Cap = 0) {
    $o = New-Object TcAutomation.ErrorListComOptions
    $o.SettleMs = 1; $o.MaxMs = 5000; $o.CapMs = 5000; $o.PerRowMs = 15; $o.ReserveMs = 0; $o.MaxRowsPerSeverity = $Cap
    $o
}
function Reset-Seq([int]$Start = 10, [int]$GrowCalls = 2147483647) {
    $s = New-Object TcAutomation.SeqState
    $s.Start = $Start; $s.GrowCalls = $GrowCalls
    [TcAutomation.Fakes]::Seq = $s
    $s
}
function Reset-Rows([int]$Errors, [int]$Warnings) {
    $s = New-Object TcAutomation.RowsState
    for ($i = 1; $i -le $Errors; $i++) { $s.Errs.Add("e$i") }
    for ($i = 1; $i -le $Warnings; $i++) { $s.Warns.Add("w$i") }
    [TcAutomation.Fakes]::Rows = $s
    $s
}

try {
    # --- A: WaitSettled ---
    $st = Reset-Seq -Start 10
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions))
    Check 'A1 the count grows on every read (up to the wait limit): not settled, ok, start 10 -> end > 10' ($w.Ok -and -not $w.Settled -and $w.StartCount -eq 10 -and $w.EndCount -gt 10 -and $w.Polls -gt 5) (J @{ ok = $w.Ok; settled = $w.Settled; s = $w.StartCount; e = $w.EndCount; polls = $w.Polls; ms = $w.WaitedMs })
    Check 'A1 it gave up at the limit (not after the stable time), the first 5 rows after the start count are sampled' ($w.WaitedMs -ge 700 -and $w.WaitedMs -lt 3000 -and $w.NewRows.Count -eq 5 -and $w.NewRows[0].Description -eq "'PlcTask' (350): | log row 11" -and $w.NewRows[4].Description -eq "'PlcTask' (350): | log row 15") (J @{ ms = $w.WaitedMs; rows = @($w.NewRows | ForEach-Object { $_.Description }) })

    $st = Reset-Seq -Start 10 -GrowCalls 4
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions))
    Check 'A2 the count grows for 4 reads, then stands still: settled after the stable time (>= 200 ms), end = start + 4, no row read' ($w.Ok -and $w.Settled -and $w.StartCount -eq 10 -and $w.EndCount -eq 14 -and $w.WaitedMs -ge 200 -and $w.WaitedMs -lt 800 -and $st.RowCalls -eq 0 -and $w.NewRows.Count -eq 0) (J @{ settled = $w.Settled; e = $w.EndCount; ms = $w.WaitedMs; rowCalls = $st.RowCalls })
    Check 'A2 the reads were counted (polls >= 4 + stable / poll) and the distinct counts are listed' ($w.Polls -ge 10 -and $w.Counts -eq '10,11,12,13,14') (J @{ polls = $w.Polls; counts = $w.Counts })

    $st = Reset-Seq -Start 7 -GrowCalls 0
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions))
    Check 'A3 a count that never changes: settled after the stable time, polls about stable / poll + 1' ($w.Ok -and $w.Settled -and $w.StartCount -eq 7 -and $w.EndCount -eq 7 -and $w.Polls -ge 4 -and $w.Polls -le 14) (J @{ polls = $w.Polls; ms = $w.WaitedMs })
    $st = Reset-Seq -Start 7 -GrowCalls 0
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions))
    Check 'A3b the buttons of the counted view are reported (read only): Errors / Warnings / Messages all on in the fake' ($w.FlagsRead -and $w.FlagsBefore[0] -and $w.FlagsBefore[1] -and $w.FlagsBefore[2]) (J $w.FlagsBefore)

    $st = Reset-Seq
    $st.Exists = $false
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions))
    Check 'A4 no Error List window: skipped (nothing to watch), not settled-false, no Count read' ($w.Ok -and $w.Skipped -and $w.Settled -and $w.Reason -eq 'no-window' -and $st.CountCalls -eq 0) (J @{ reason = $w.Reason; counts = $st.CountCalls })

    $st = Reset-Seq
    $st.ThrowOnCount = $true
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions))
    Check 'A5 a COM error in Count: ok = false, reason com-error (the caller reads anyway), never thrown' (-not $w.Ok -and $w.Reason -eq 'com-error' -and $w.HResult -ne 0) (J @{ ok = $w.Ok; reason = $w.Reason; hr = $w.HResult })

    # review of PR #362 (B3): a list that dropped to 0 during the wait is not settled after the usual stable time: XAE clears it and fills it
    # again (measured: 202 -> 0 for 21.5 s). The 0 has to last ZeroAfterDropMs, else the wait ends not settled (the caller does not read).
    $st = Reset-Seq; $st.Script = @(40, 0)
    $o = New-WaitOptions; $o.ZeroAfterDropMs = 2000
    $w = [TcAutomation.Fakes]::Wait($o)
    Check 'A7 40 -> 0 and 0 for the rest of the wait (0 has to last 2000 ms, the wait 800 ms): not settled, decreased, end 0' ($w.Ok -and -not $w.Settled -and $w.Decreased -and $w.EndCount -eq 0) (J @{ settled = $w.Settled; dec = $w.Decreased; e = $w.EndCount; ms = $w.WaitedMs })
    $st = Reset-Seq; $st.Script = @(40, 0, 0, 0, 0, 40)
    $o = New-WaitOptions; $o.ZeroAfterDropMs = 2000
    $w = [TcAutomation.Fakes]::Wait($o)
    Check 'A7b 40 -> 0 -> 40 again: settled at 40 after the stable time' ($w.Ok -and $w.Settled -and $w.EndCount -eq 40 -and $w.Counts -eq '40,0,40') (J @{ settled = $w.Settled; e = $w.EndCount; counts = $w.Counts })
    $st = Reset-Seq; $st.Script = @(40, 0)
    $o = New-WaitOptions; $o.ZeroAfterDropMs = 300
    $w = [TcAutomation.Fakes]::Wait($o)
    Check 'A7c 40 -> 0 and the 0 lasts ZeroAfterDropMs (300 ms) inside the wait: settled, end 0 (an empty list that is really empty)' ($w.Ok -and $w.Settled -and $w.EndCount -eq 0 -and $w.WaitedMs -ge 300) (J @{ settled = $w.Settled; e = $w.EndCount; ms = $w.WaitedMs })
    $st = Reset-Seq; $st.Script = @(30, 25, 25)
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions))
    Check 'A7d a drop to another count than 0 (rows of an earlier build removed): settled after the usual stable time' ($w.Ok -and $w.Settled -and $w.EndCount -eq 25 -and $w.WaitedMs -lt 600) (J @{ settled = $w.Settled; e = $w.EndCount; ms = $w.WaitedMs })
    # M1: the stable time counts from the first Count that was read, not from the start of the wait (a slow first Count is no stable time)
    $st = Reset-Seq; $st.Script = @(5, 6); $st.FirstCountDelayMs = 300
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions))
    Check 'A8 the first Count takes 300 ms (stable time 200 ms): not taken as stable, the change to 6 is seen, end 6' ($w.Ok -and $w.Settled -and $w.Polls -gt 1 -and $w.EndCount -eq 6) (J @{ polls = $w.Polls; e = $w.EndCount; counts = $w.Counts })
    # B3: the Count read again after the wait (for the sample rows) is lower: that is a drop as well
    $st = Reset-Seq; $st.Script = @(10, 11, 12, 5)
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions -Poll 400 -Stable 500 -Max 800))
    Check 'A9 10, 11, 12 in the wait, 5 at the Count after it: decreased, end 5' ($w.Ok -and -not $w.Settled -and $w.Decreased -and $w.EndCount -eq 5) (J @{ settled = $w.Settled; dec = $w.Decreased; e = $w.EndCount; calls = $st.CountCalls })

    # the real defaults of the task: 1 s poll, 5 s stable, 30 s at most
    $d = New-Object TcAutomation.ErrorListSettleOptions
    Check 'A6 defaults: poll 1000 ms, stable 5000 ms, wait limit 30000 ms, 5 sample rows' ($d.PollMs -eq 1000 -and $d.StableMs -eq 5000 -and $d.MaxWaitMs -eq 30000 -and $d.SampleRows -eq 5) (J $d)
    $v = & $mod { @($script:TcErrorListSettlePollMs, $script:TcErrorListSettleStableMs, $script:TcErrorListSettleMaxMs, $script:TcErrorListRowCap, $script:TcBuildErrorListReadTimeoutSec) }
    Check 'A6 module settings: 1000 / 5000 / 30000 ms, row cap 500, read limit 75 s (60 s for the Error rows)' ((J $v) -eq '[1000,5000,30000,500,75]') (J $v)

    $z = & $mod { $script:TcErrorListSettleZeroAfterDropMs }
    Check 'A6b a 0 after a drop has to last 25 s (longer than the 21.5 s measured), inside the 30 s wait' ($z -eq 25000 -and $z -gt 21500 -and $z -lt 30000) (J $z)

    # --- B: the row cap ---
    # 3 verdict shapes of the cap, in the reader: errors and warnings capped / only warnings capped / nothing capped
    $s = Reset-Rows -Errors 5 -Warnings 4
    $r = [TcAutomation.Fakes]::Read((New-ReadOptions -Cap 3))
    Check 'B1 cap 3, 5 errors + 4 warnings: ok, the first 3 rows of each, both flagged, the counts are the full ones, the sum check holds' ($r.Ok -and $r.Errors.Count -eq 3 -and $r.Warnings.Count -eq 3 -and $r.ErrorsTruncated -and $r.WarningsTruncated -and -not $r.MessagesTruncated -and $r.ErrorCount -eq 5 -and $r.WarningCount -eq 4 -and $r.AllCount -eq 9 -and $r.Errors[0].Description -eq 'E:e1' -and $r.Errors[2].Description -eq 'E:e3') (J @{ ok = $r.Ok; reason = $r.Reason; e = $r.Errors.Count; w = $r.Warnings.Count; ec = $r.ErrorCount; wc = $r.WarningCount; all = $r.AllCount })
    Check 'B1 the budget grew with the 6 rows that were fetched, not with the 9 that exist (6 rows, read twice), stage done' ($r.Stage -eq 'done' -and $s.RowCalls -eq 12) (J @{ rowCalls = $s.RowCalls; stage = $r.Stage })

    $s = Reset-Rows -Errors 2 -Warnings 4
    $r = [TcAutomation.Fakes]::Read((New-ReadOptions -Cap 3))
    Check 'B2 cap 3, 2 errors + 4 warnings: errors complete and NOT flagged, only the warnings are flagged and capped (total 4)' ($r.Ok -and -not $r.ErrorsTruncated -and $r.ErrorsComplete -and $r.Errors.Count -eq 2 -and $r.WarningsTruncated -and -not $r.WarningsComplete -and $r.Warnings.Count -eq 3 -and $r.WarningCount -eq 4) (J @{ et = $r.ErrorsTruncated; wt = $r.WarningsTruncated; e = $r.Errors.Count; w = $r.Warnings.Count })

    $s = Reset-Rows -Errors 5 -Warnings 4
    $r = [TcAutomation.Fakes]::Read((New-ReadOptions -Cap 0))
    Check 'B3 no cap (0, every other caller): every row, nothing flagged' ($r.Ok -and $r.Errors.Count -eq 5 -and $r.Warnings.Count -eq 4 -and -not $r.ErrorsTruncated -and -not $r.WarningsTruncated -and $r.ErrorsComplete -and $r.WarningsComplete) (J @{ e = $r.Errors.Count; w = $r.Warnings.Count })
    $s = Reset-Rows -Errors 3 -Warnings 3
    $r = [TcAutomation.Fakes]::Read((New-ReadOptions -Cap 3))
    Check 'B3b exactly cap rows is not truncated (3 of 3)' ($r.Ok -and -not $r.ErrorsTruncated -and -not $r.WarningsTruncated -and $r.Errors.Count -eq 3) (J @{ et = $r.ErrorsTruncated })

    # a row arrives while the rows are read. #343 (note for a list that changed during the read) is NOT part of this branch: here the
    # read is repeated (count-changed) and the result is the list as it is after the last repeat, or count-unstable.
    $s = Reset-Rows -Errors 4 -Warnings 1
    $s.InsertAtRowCall = 3
    $r = [TcAutomation.Fakes]::Read((New-ReadOptions -Cap 0))
    Check 'B4 one row arrives during the error rows (without #343): the error read is repeated, ends ok with 5 error rows, no note field exists yet' ($r.Ok -and $r.Errors.Count -eq 5 -and $r.ErrorCount -eq 5 -and $s.InsertedRows -eq 1 -and ($r.GetType().GetField('Note') -eq $null)) (J @{ ok = $r.Ok; reason = $r.Reason; e = $r.Errors.Count; ins = $s.InsertedRows })
    $s = Reset-Rows -Errors 4 -Warnings 1
    $s.InsertAtRowCall = 2; $s.InsertEvery = 1
    $r = [TcAutomation.Fakes]::Read((New-ReadOptions -Cap 0))
    Check 'B5 a row arrives on every read of a row (the list never stands still): count-unstable, not ok, the rows read so far are kept (partial)' (-not $r.Ok -and $r.Reason -eq 'count-unstable' -and $r.Partial -and $r.Stage -eq 'errors') (J @{ ok = $r.Ok; reason = $r.Reason; partial = $r.Partial; stage = $r.Stage })
    Check 'B5 the timing of every kind of call is reported also on that failure (refilters / counts / rows / sleeps)' ($r.Timing -match 'refilters=\d+ refilterMs=\d+ rows=\d+ rowMs=\d+ sleeps=\d+ sleepMs=\d+') $r.Timing

    # --- S: where the time of a read went, per stage ---
    function Stage($R, [string]$Name) { @($R.Stages | Where-Object { $_.Name -eq $Name })[0] }
    function Names($R) { (@($R.Stages) | ForEach-Object { $_.Name }) -join ',' }
    $s = Reset-Rows -Errors 2 -Warnings 2000
    $s.Messages = 300
    $o = New-ReadOptions -Cap 500; $o.FetchMessages = $false
    $r = [TcAutomation.Fakes]::Read($o)
    $w = Stage $r 'warnings'
    Check 'S1 long list (2 errors, 2000 warnings, 300 messages) with the cap of Build-TcProject: ok, stages in order, each with its count' ($r.Ok -and (Names $r) -eq 'open,all-count,errors,warnings,messages,restore' -and (Stage $r 'all-count').Count -eq 2302 -and (Stage $r 'errors').Count -eq 2 -and $w.Count -eq 2000 -and (Stage $r 'messages').Count -eq 300) (J $r.Stages)
    Check 'S1 the warnings stage read 500 rows twice, the messages were only counted, every stage complete' ($w.RowsRead -eq 1000 -and $w.RowPasses -eq 2 -and (Stage $r 'messages').RowsRead -eq 0 -and @($r.Stages | Where-Object { -not $_.Complete }).Count -eq 0) (J $r.Stages)
    $s = Reset-Rows -Errors 2 -Warnings 2000
    $s.RowDelayMs = 2
    $o = New-ReadOptions -Cap 0; $o.MaxMs = 400; $o.CapMs = 400
    $r = [TcAutomation.Fakes]::Read($o)
    $w = Stage $r 'warnings'
    Check 'S2 the same list without a cap and 2 ms per row in 400 ms: the Error rows stand, warnings not read in time (othersUnfinished), the errors stage is complete, the warnings stage is not, its count says 2000 and how many rows were read' ($r.Ok -and $r.ErrorsComplete -and $r.OthersUnfinished -and -not $r.WarningsComplete -and (Stage $r 'errors').Complete -and -not $w.Complete -and $w.Count -eq 2000 -and $w.RowsRead -gt 0 -and $w.RowsRead -lt 2000 -and $w.RowsRead -eq $r.Warnings.Count) (J $r.Stages)
    Check 'S2 the time is in the rows of that stage (rowMs is most of the stage and of the read)' ($w.RowMs -gt 0.6 * $w.Ms -and $w.Ms -gt 0.5 * $r.Ms) (J @{ ms = $r.Ms; stages = $r.Stages })
    $sum = 0.0; foreach ($x in $r.Stages) { $sum += $x.Ms }
    Check 'S2 the stages add up to the whole read (readMs), nothing is left unexplained' ([Math]::Abs($sum - $r.Ms) -lt 50) "sum=$sum ms=$($r.Ms)"
    # a timeout in every stage: the Count of that view is slow (the IDE filters the list again after a button change)
    # (in warnings / messages it does not end the read: the Error rows stand)
    foreach ($case in @(@(3, 'all-count', 'open,all-count,restore'), @(0, 'errors', 'open,all-count,errors,restore'), @(1, 'warnings', 'open,all-count,errors,warnings,messages,restore'), @(2, 'messages', 'open,all-count,errors,warnings,messages,restore'))) {
        $s = Reset-Rows -Errors 2 -Warnings 3
        $s.Messages = 4; $s.SlowView = $case[0]; $s.CountDelayMs = 400
        $o = New-ReadOptions; $o.MaxMs = 300; $o.CapMs = 300
        $r = [TcAutomation.Fakes]::Read($o)
        $x = Stage $r $case[1]
        Check "S3 timeout in '$($case[1])': named by stage, that stage has the time in Count (>= 390 ms, no row time), the stages before it are complete" ($(if ($case[0] -in 1, 2) { $r.Ok -and $r.OthersUnfinished -and $r.ErrorsComplete -and -not $r.MessagesComplete } else { -not $r.Ok -and $r.Reason -eq 'timeout' -and $r.Stage -eq $case[1] }) -and (Names $r) -eq $case[2] -and -not $x.Complete -and $x.CountMs -ge 390 -and $x.RowMs -lt 100 -and @($r.Stages | Where-Object { -not $_.Complete })[0].Name -eq $case[1]) (J $r.Stages)
        if ($case[0] -ne 3) { Check "S3 '$($case[1])': the slow Count is the one after the button change (refilterMs)" ($x.Refilters -ge 1 -and $x.RefilterMs -ge 390) (J $x) }
    }
    # the case of the real machine (pr343d-verify KS2/27-c2: rows=1521 for 521 rows shown, 34 of 38 s): rows that keep arriving
    $s = Reset-Rows -Errors 2 -Warnings 20
    $s.InsertWarnings = $true; $s.InsertAtRowCall = 5; $s.InsertEvery = 10
    $r = [TcAutomation.Fakes]::Read((New-ReadOptions))
    $w = Stage $r 'warnings'
    Check 'S4 a warning arrives during every reading: the Error rows stand, warnings not complete, the stage shows all readings and all their rows, not only the last' ($r.Ok -and $r.ErrorsComplete -and $r.OthersUnfinished -and -not $r.WarningsComplete -and $w.RowPasses -gt 3 -and $w.RowsRead -gt 2 * $r.Warnings.Count) (J $r.Stages)

    # S5: every field of the stages adds up to the total in the timing text (a stage holds its own share, not a running total), also when the
    # sum of the three severities does not fit the all-on count and everything is read once more
    $s = Reset-Rows -Errors 4 -Warnings 5
    $s.Messages = 2; $s.AllShort = 4; $s.RowDelayMs = 3; $s.EveryCountDelayMs = 4; $s.FlagDelayMs = 3
    $o = New-ReadOptions; $o.SettleMs = 5
    $r = [TcAutomation.Fakes]::Read($o)
    Check 'S5 the counts do not add up (10 of 11): recount, the three reads again, ok' ($r.Ok -and $r.AllCount -eq 11 -and (Names $r) -eq 'open,all-count,errors,warnings,messages,recount,errors,warnings,messages,recount,restore') (Names $r)
    Check 'S5 the count of each stage is its own: all-count 10, recount 10, then 11, none (-1) in open and restore' ((Stage $r 'all-count').Count -eq 10 -and (Stage $r 'recount').Count -eq 10 -and @($r.Stages | Where-Object { $_.Name -eq 'recount' })[1].Count -eq 11 -and (Stage $r 'open').Count -eq -1 -and (Stage $r 'restore').Count -eq -1) (J $r.Stages)
    $total = @{}
    foreach ($m in [regex]::Matches($r.Timing, '(\w+)=(\d+)')) { $total[$m.Groups[1].Value] = [double]$m.Groups[2].Value }
    $off = @()
    foreach ($f in @(@('Counts', 'counts'), @('CountMs', 'countMs'), @('Refilters', 'refilters'), @('RefilterMs', 'refilterMs'), @('RowsRead', 'rows'), @('RowMs', 'rowMs'), @('FlagSetMs', 'flagSetMs'), @('SleepMs', 'sleepMs'))) {
        $sumF = 0.0; foreach ($x in $r.Stages) { $sumF += [double]$x.($f[0]) }
        # the text has whole ms, cut down
        if ($total[$f[1]] -le 0 -or $sumF -lt $total[$f[1]] - 0.01 -or $sumF -ge $total[$f[1]] + 1.01) { $off += "$($f[0]): stages $sumF, timing $($total[$f[1]])" }
    }
    Check 'S5 every field of the stages adds up to the total of the timing text' ($off.Count -eq 0) ($off -join '; ')

    # --- G: rows that arrive during the read ---
    function New-BuildOptions([int]$MinMs = 0, [switch]$Always) { $o = New-ReadOptions -Cap 500; $o.FetchMessages = $false; $o.ConfirmErrors = $true; $o.ConfirmMinMs = $MinMs; $o.ConfirmAlways = [bool]$Always; $o }
    # what a caller would take: ok and (confirmed, or the sum fits)
    function Taken($r) { $r.Ok -and ($r.ErrorsConfirmed -or $r.ErrorCount + $r.WarningCount + $r.MessageCount -eq $r.AllCount) }
    function RJ($r, $s) { J @{ ok = $r.Ok; reason = $r.Reason; confirmed = $r.ErrorsConfirmed; warnChanged = $r.WarningsChanged; all = $r.AllCount; e = $r.ErrorCount; w = $r.WarningCount; rows = @($r.Errors | ForEach-Object { $_.Description }); views = $s.ViewLog; stages = (Names $r) } }
    $one = 'open,all-count,errors,warnings,messages,recount,restore'
    $s = Reset-Rows -Errors 7 -Warnings 10
    $s.Enter = '3:W'
    $r = [TcAutomation.Fakes]::Read((New-ReadOptions))
    Check 'G1 one log row arrives before the warnings are read (A1 of 2026-12-16: 412 against 411): the second all-on count fits, nothing is read twice' ($r.Ok -and (Names $r) -eq $one -and $r.AllCount -eq 18 -and $r.ErrorCount + $r.WarningCount -eq 18 -and $r.Warnings.Count -eq 11 -and $r.WarningsComplete -and -not $r.ErrorsConfirmed) (RJ $r $s)
    $s = Reset-Rows -Errors 7 -Warnings 10
    $s.Enter = '3:W,5:W'
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    Check 'G2 another row before the second all-on count (build): the Error rows are read a second time and are the same -> ok, ErrorsConfirmed, warnings read once' ($r.Ok -and $r.ErrorsConfirmed -and $r.Errors.Count -eq 7 -and $s.ViewLog.StartsWith('AEWMAE') -and (Names $r) -eq 'open,all-count,errors,warnings,messages,recount,confirm-errors,restore') (RJ $r $s)
    $s = Reset-Rows -Errors 7 -Warnings 10
    $s.Enter = '3:W,5:W'
    $r = [TcAutomation.Fakes]::Read((New-ReadOptions))
    Check 'G2 the same for a caller that is no build (Check, GetBuildErrors): no second Error read decides, everything is read again' ($r.Ok -and -not $r.ErrorsConfirmed -and $s.ViewLog.StartsWith('AEWMAEWM') -and $r.ErrorCount + $r.WarningCount -eq $r.AllCount) (RJ $r $s)

    # the counterparts: an error row that the first Error read did not have
    $s = Reset-Rows -Errors 3 -Warnings 10
    $s.Enter = '3:W,3:W,5:W'; $s.HideErrorViews = 1
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    Check 'G3 the first Error read misses a row, log rows hide it in the sum: the second Error read shows it, the result has all 3 error rows' ($r.Ok -and $r.ErrorCount -eq 3 -and @($r.Errors | Where-Object { $_.Description -eq 'E:e3' }).Count -eq 1) (RJ $r $s)
    $s = Reset-Rows -Errors 3 -Warnings 10
    $s.Enter = '3:W,4:E,5:W'
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    Check 'G4 an error row arrives after the first Error read: not confirmed with the old rows, the result has the new one' ($r.Ok -and $r.ErrorCount -eq 4 -and @($r.Errors | Where-Object { $_.Description -eq 'E:inserted 2' }).Count -eq 1) (RJ $r $s)
    $s = Reset-Rows -Errors 3 -Warnings 10
    $s.Enter = '3:W,5:W,6:X'
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    Check 'G4 the second Error read has the same number of rows but another one: not confirmed with the old rows, the result has the new one' ($r.Ok -and $r.ErrorCount -eq 3 -and @($r.Errors | Where-Object { $_.Description -eq 'E:replaced' }).Count -eq 1) (RJ $r $s)
    $s = Reset-Rows -Errors 3 -Warnings 10
    $s.Enter = '3:W,5:C'
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    Check 'G4 the list is cleared during the read (0 of 14 rows left): not ok, not a clean list with 0 errors' (-not $r.Ok -and $r.Reason -eq 'count-unstable') (RJ $r $s)
    $s = Reset-Rows -Errors 3 -Warnings 10
    $s.Enter = ((3..60) | ForEach-Object { "${_}:W,${_}:E" }) -join ','
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    Check 'G5 error rows keep arriving (a log that writes Error rows): never ok' (-not $r.Ok -and $r.Reason -eq 'count-unstable' -and -not $r.ErrorsConfirmed) (RJ $r $s)
    $s = Reset-Rows -Errors 3 -Warnings 10
    $s.Enter = '3:W,5:W'; $s.LagCounts = 2
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    Check 'G6 every button change shows the view before for 2 Counts (4024: the list follows late): no row of another severity among the errors' ((-not $r.Ok) -or ($r.ErrorCount -eq 3 -and @($r.Errors | Where-Object { $_.Description -notmatch '^E:' }).Count -eq 0)) (RJ $r $s)
    $bad = @()
    foreach ($lag in 1, 3, 6, 1000) { foreach ($enter in '', '3:W', '2:W,3:W,4:W,5:W') { foreach ($ne in 0, 1, 7) { foreach ($nw in 0, 7, 12) { foreach ($always in $false, $true) {
        $s = Reset-Rows -Errors $ne -Warnings $nw
        $s.Enter = $enter; $s.LagCounts = $lag
        $r = [TcAutomation.Fakes]::Read((New-BuildOptions -MinMs 5 -Always:$always))
        if ((Taken $r) -and $r.ErrorCount -ne $ne) { $bad += "lag $lag enter '$enter' e $ne w $nw always ${always}: $($r.ErrorCount) errors ($($s.ViewLog))" }
    } } } } }
    Check 'G6 no mix of lag (1 / 3 / 6 Counts, or for ever) and arriving log rows gives a wrong number of errors that a caller would take' ($bad.Count -eq 0) ($bad[0..4] -join '; ')

    # the warnings never stand still
    $s = Reset-Rows -Errors 2 -Warnings 20
    $s.InsertWarnings = $true; $s.InsertAtRowCall = 5; $s.InsertEvery = 10
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    Check 'G7 a log row arrives during every pass over the warnings (build): 2 passes, then the warnings count as incomplete, the errors are read twice and decide' ($r.Ok -and $r.ErrorsConfirmed -and $r.WarningsChanged -and -not $r.WarningsComplete -and $r.ErrorCount -eq 2 -and (Stage $r 'warnings').RowPasses -eq 2) (RJ $r $s)
    $s = Reset-Rows -Errors 2 -Warnings 20
    $s.InsertWarnings = $true; $s.InsertAtRowCall = 5; $s.InsertEvery = 10; $s.HideErrorViews = 1
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    Check 'G7 the same with an error row the first Error read did not have: the result has both error rows' ($r.Ok -and $r.ErrorCount -eq 2 -and $r.Errors.Count -eq 2) (RJ $r $s)

    # the list never stood still before the read: two Error reads at least MinMs apart, also when the sum fits
    $s = Reset-Rows -Errors 2 -Warnings 3
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions -MinMs 400 -Always))
    Check 'G8 ConfirmAlways: the Error rows are read twice, 400 ms apart, although the sum fits' ($r.Ok -and $r.ErrorsConfirmed -and $sw.ElapsedMilliseconds -ge 400 -and $s.ViewLog.StartsWith('AEWMAE')) (RJ $r $s)
    $s = Reset-Rows -Errors 2 -Warnings 3
    $s.Enter = '6:E,11:E'
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions -MinMs 50 -Always))
    Check 'G8 an error row arrives between the two Error reads, in both rounds: not ok' (-not $r.Ok -and $r.Reason -eq 'count-unstable') (RJ $r $s)
    $s = Reset-Rows -Errors 2 -Warnings 3
    $o = New-BuildOptions -MinMs 5000 -Always; $o.MaxMs = 300; $o.CapMs = 300
    $r = [TcAutomation.Fakes]::Read($o)
    Check 'G8 no time left for the second read: timeout, not ok' (-not $r.Ok -and $r.Reason -eq 'timeout') (RJ $r $s)
    $s = Reset-Rows -Errors 600 -Warnings 3
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions -MinMs 1 -Always))
    Check 'G9 more error rows than the cap cannot be confirmed (only 500 were read)' (-not $r.Ok -and -not $r.ErrorsConfirmed) (RJ $r $s)

    # G11 the Error view lacks a row or two and log rows hide it in the sum (review B1, a load error row: no build summary knows it)
    foreach ($hide in 1, 2) {
        $s = Reset-Rows -Errors 3 -Warnings 10
        $s.Enter = '3:W,3:W,3:W,5:W'; $s.HideErrorViews = 1; $s.HideRows = $hide
        $r = [TcAutomation.Fakes]::Read((New-BuildOptions -MinMs 20))
        Check "G11 $hide row(s) missing in the first Error view only: never taken without them" (-not (Taken $r) -or $r.ErrorCount -eq 3) (RJ $r $s)
        $s = Reset-Rows -Errors 3 -Warnings 10
        $s.Enter = '3:W,3:W,3:W,5:W,9:W,9:W,9:W,11:W'; $s.HideErrorMs = 300; $s.HideRows = $hide
        $r = [TcAutomation.Fakes]::Read((New-BuildOptions -MinMs 800))
        Check "G11 $hide row(s) missing for 300 ms after EVERY change to the Error view: the second look waits 800 ms in that view, sees them -> not taken without them" (-not (Taken $r) -or $r.ErrorCount -eq 3) (RJ $r $s)
    }
    $s = Reset-Rows -Errors 3 -Warnings 10
    $s.Enter = '3:W,3:W,3:W,5:W'; $s.HideErrorViews = 1000
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions -MinMs 20))
    Check 'G11 KNOWN LIMIT, not a wanted result: the row is missing in every Error view however long it is shown -> confirmed with 2 of 3 rows, the reader cannot tell (change this check when something else catches it)' ($r.Ok -and $r.ErrorsConfirmed -and $r.ErrorCount -eq 2) (RJ $r $s)
    $s = Reset-Rows -Errors 3 -Warnings 10
    $s.Enter = '3:W'; $s.HideErrorViews = 1000
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions -MinMs 20))
    Check 'G11 KNOWN LIMIT (older than #345, the same on master): one error row missing and exactly one log row arriving make the sum fit the first all-on count -> taken with 2 of 3 rows' ($r.Ok -and -not $r.ErrorsConfirmed -and (Taken $r) -and $r.ErrorCount -eq 2) (RJ $r $s)
    # G12 the wait of the second look costs nothing when the sum fits
    foreach ($enter in '', '3:W') {
        $s = Reset-Rows -Errors 3 -Warnings 10
        $s.Enter = $enter
        $r = [TcAutomation.Fakes]::Read((New-BuildOptions -MinMs 4000))
        Check "G12 the sum fits (at once, or after the second all-on count; enter '$enter'): no second look, no wait" ($r.Ok -and -not $r.ErrorsConfirmed -and $r.Ms -lt 2000 -and $s.ViewLog -notmatch 'E.*E') (RJ $r $s)
    }
    # G13 an error row arrives after the rows of the second look were read, before its last Count
    $s = Reset-Rows -Errors 3 -Warnings 10
    $s.Enter = '3:W,5:W'
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    # the 4th Count of the second look: 2 for a stable count, 1 after the rows, then the last one (a fixed number: not taken from the code under test)
    $k = 4; foreach ($x in $r.Stages) { if ($x.Name -eq 'confirm-errors') { break }; $k += $x.Counts }
    $s = Reset-Rows -Errors 3 -Warnings 10
    $s.Enter = '3:W,5:W'; $s.ErrorAtCount = $k
    $r = [TcAutomation.Fakes]::Read((New-BuildOptions))
    Check "G13 the last Count of the second look (call $k) sees a new error row: not confirmed with the old 3 rows" ($k -gt 5 -and $s.Errs.Count -eq 4 -and (-not (Taken $r) -or $r.ErrorCount -eq 4)) (RJ $r $s)

    $st = Reset-Seq -Start 10
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions))
    Check 'G10 the wait says whether the count ever went down: only grew' (-not $w.Settled -and -not $w.Decreased) (J @{ d = $w.Decreased })
    $st = Reset-Seq -Start 900; $st.Step = -1
    $w = [TcAutomation.Fakes]::Wait((New-WaitOptions))
    Check 'G10 went down (the list was cleared and filled again)' (-not $w.Settled -and $w.Decreased) (J @{ d = $w.Decreased })

    # ---------------------------------------------------------------- PowerShell side
    # --- C: Get-TcErrorListViaCom with a mocked reader ---
    & $mod {
        $script:TcDte = [PSCustomObject]@{ Version = '17.0' }
        $script:TcIdeConnected = $true
        $script:TcIdeProcessId = $PID
        function script:Initialize-TcErrorListComTypes { [CmdletBinding()] param([int]$IdeProcessId) [PSCustomObject]@{ ok = $true; reason = $null } }
        function script:Invoke-TcComRetry {
            [CmdletBinding()] param([scriptblock]$ScriptBlock, [int]$MaxRetries, [string]$OperationName, [int]$TimeoutSec)
            if ($OperationName -eq 'DTE.Version') { return '17.0' }
            if ($OperationName -eq 'Read build output') { return $global:PaneRead }
            & $ScriptBlock
        }
        function script:Read-TcErrorListCom {
            [CmdletBinding()] param([int]$MaxMs, [int]$CapMs, [bool]$FetchWarnings = $true, [bool]$FetchMessages = $true, [bool]$ReadLevel = $true, [int]$MaxRowsPerSeverity = 0, [bool]$ConfirmErrors = $false, [int]$ConfirmMinMs = 0, [bool]$ConfirmAlways = $false)
            $global:ReadCap = $MaxRowsPerSeverity
            $global:ReadConfirm = "$ConfirmErrors/$ConfirmMinMs/$ConfirmAlways"
            $global:ComRead
        }
        function script:Get-TcBuildOutputPane { [CmdletBinding()] param($Dte) $global:PaneRead }
    }
    $global:PaneRead = [PSCustomObject]@{ status = 'unreadable'; text = '' }
    function Row([string]$Desc, [string]$File = 'C:\p\Main.TcPOU (Impl)', [int]$Line = 45) {
        [PSCustomObject]@{ Level = 2; Description = $Desc; FileName = $File; Line = $Line; Column = 1; Project = 'A\B\Plc.plcproj' }
    }
    function Set-Com([hashtable]$o) {
        $d = @{ ok = $true; reason = ''; error = ''; caption = 'Error List'; allCount = 0; flagsRestored = $true; flagsChanged = $true; flagsBefore = @($true, $true, $true); ms = 12.5
            timing = 'flagSets=3 flagSetMs=20 counts=9 countMs=1500 refilters=3 refilterMs=1450 rows=86 rowMs=1100 sleeps=4 sleepMs=400'; stage = 'done'
            errorsTruncated = $false; warningsTruncated = $false; messagesTruncated = $false
            errors = @(); warnings = @(); messages = @() }
        foreach ($k in $o.Keys) { $d[$k] = $o[$k] }
        if (-not $d.ContainsKey('errorCount')) { $d['errorCount'] = @($d.errors).Count }
        if (-not $d.ContainsKey('warningCount')) { $d['warningCount'] = @($d.warnings).Count }
        if (-not $d.ContainsKey('messageCount')) { $d['messageCount'] = @($d.messages).Count }
        $global:ComRead = [PSCustomObject]$d
    }
    function ViaCom([hashtable]$p = @{}) { & $mod { param($h) Get-TcErrorListViaCom @h } $p }

    # C1: the read fails before one row was read (the #345 case: time spent, nothing to show): the timing comes back anyway
    Set-Com @{ ok = $false; reason = 'timeout'; allCount = 86; errorCount = -1; warningCount = -1; messageCount = -1; stage = 'errors'; ms = 36000
        timing = 'flagSets=2 flagSetMs=30 counts=5 countMs=31000 refilters=2 refilterMs=900 rows=0 rowMs=0 sleeps=300 sleepMs=30000' }
    $r = ViaCom @{ IncludeMessages = $false }
    Check 'C1 failed read without any row: rejected, and comRead carries reason / stage / readMs / the timing text / the counts reached / rowsRead 0' (-not $r.accepted -and $null -ne $r.comRead -and $r.comRead.reason -eq 'timeout' -and $r.comRead.stage -eq 'errors' -and $r.comRead.readMs -eq 36000 -and $r.comRead.timing -match 'sleepMs=30000' -and $r.comRead.expected.all -eq 86 -and $null -eq $r.comRead.expected.errors -and $r.comRead.rowsRead -eq 0) (J $r.comRead)
    Check 'C1 a reader without stages (older helper) gives an empty list, the time before the read is there' (@($r.comRead.stages).Count -eq 0 -and $null -ne $r.comRead.prepareMs) (J $r.comRead)
    $stages = @([PSCustomObject]@{ name = 'all-count'; complete = $true; ms = 900; count = 2107; rowsRead = 0 }, [PSCustomObject]@{ name = 'warnings'; complete = $false; ms = 28000; count = 2100; rowsRead = 1300 })
    Set-Com @{ ok = $false; reason = 'timeout'; allCount = 2107; errorCount = 7; warningCount = -1; messageCount = -1; stage = 'warnings'; ms = 29300; stages = $stages; attempts = 2; callMs = 31400 }
    $r = ViaCom @{ IncludeMessages = $false }
    Check 'C1b the stages of the reader, the number of attempts and the time of the whole call reach comRead' (@($r.comRead.stages).Count -eq 2 -and $r.comRead.stages[1].name -eq 'warnings' -and $r.comRead.stages[1].count -eq 2100 -and $r.comRead.stages[1].rowsRead -eq 1300 -and $r.comRead.attempts -eq 2 -and $r.comRead.callMs -eq 31400) (J $r.comRead)
    Set-Com @{ allCount = 0; stages = $stages; attempts = 1; callMs = 30 }
    $r = ViaCom @{ ZeroErrorsKnown = $true }
    Check 'C1c a read that succeeded has the same fields (to compare with)' ($r.accepted -and @($r.data.comRead.stages).Count -eq 2 -and $r.data.comRead.attempts -eq 1 -and $null -ne $r.data.comRead.prepareMs) (J $r.data.comRead)
    Set-Com @{ ok = $false; reason = 'timeout'; allCount = 86; errorCount = 60; warningCount = -1; messageCount = -1; stage = 'warnings'; errors = @((Row 'e1'), (Row 'e2')); ms = 30000 }
    $r = ViaCom @{}
    Check 'C2 failed read with rows: the partial result keeps its timing, and comRead is there too (rowsRead 2, expected.errors 60)' (-not $r.accepted -and $r.partial.timing -match 'refilterMs=1450' -and $r.comRead.rowsRead -eq 2 -and $r.comRead.expected.errors -eq 60 -and $r.comRead.stage -eq 'warnings') (J @{ p = $r.partial.timing; c = $r.comRead })
    # the time before the read (helper compile, DTE.Version, build pane) used up the limit: that is said too, not only 'budget exceeded'
    & $mod { function script:Initialize-TcErrorListComTypes { [CmdletBinding()] param([int]$IdeProcessId) Start-Sleep -Milliseconds 700; [PSCustomObject]@{ ok = $true; reason = $null } } }
    $r = ViaCom @{ MaxMs = 500; CapMs = 500 }
    Check 'C2b the limit was used up before the read: com-budget-exceeded with comRead.stage = prepare and prepareMs >= 600' (-not $r.accepted -and $r.reason -match '^com-budget-exceeded' -and $null -ne $r.comRead -and $r.comRead.stage -eq 'prepare' -and $r.comRead.prepareMs -ge 600) (J $r)
    & $mod { function script:Initialize-TcErrorListComTypes { [CmdletBinding()] param([int]$IdeProcessId) [PSCustomObject]@{ ok = $true; reason = $null } } }
    $r = ViaCom @{ MaxRowsPerSeverity = 500 }
    Check 'C3 the row cap is handed to the reader only when asked for (500 here, 0 below)' ($global:ReadCap -eq 500) "$($global:ReadCap)"
    Set-Com @{ allCount = 3 }
    $null = ViaCom @{}
    # a timeout before the all-on count was read: the number of rows is unknown, not 0
    $s = Reset-Rows -Errors 2 -Warnings 3
    $s.SlowView = 3; $s.CountDelayMs = 300
    $o = New-ReadOptions; $o.MaxMs = 200; $o.CapMs = 200
    $x = [TcAutomation.Fakes]::Read($o)
    Set-Com @{ ok = $false; reason = [string]$x.Reason; stage = [string]$x.Stage; allCount = [int]$x.AllCount; errorCount = [int]$x.ErrorCount; warningCount = [int]$x.WarningCount; messageCount = [int]$x.MessageCount }
    $u = ViaCom @{}
    Check 'C6 timeout in all-count: expected.all is null (unknown), not 0' ($x.Stage -eq 'all-count' -and $null -ne $u.comRead.expected.PSObject.Properties['all'] -and $null -eq $u.comRead.expected.all) (J $u.comRead)
    Set-Com @{ allCount = 0 }
    $null = ViaCom @{}
    Check 'C3 no cap asked for -> the reader is called as before (cap 0)' ($global:ReadCap -eq 0) "$($global:ReadCap)"

    # C4: a capped read: counts are the full ones, data.truncated, data.rowCap; the pane lines are not matched row by row
    $capErrs = @(1..5 | ForEach-Object { Row "'PlcTask' (350): | log $_" '' 0 })
    $capWarns = @(1..3 | ForEach-Object { Row "warn $_" })
    Set-Com @{ allCount = 12; errors = $capErrs; errorCount = 8; warnings = $capWarns; warningCount = 4; errorsTruncated = $true; warningsTruncated = $true }
    $paneText = "Main.TcPOU(209) : error: C0046: Identifier 'zz' not defined`nBuild complete -- 8 errors, 4 warnings`n========== Build: 0 succeeded, 1 failed, 0 up-to-date, 0 skipped =========="
    $r = ViaCom @{ MaxRowsPerSeverity = 500; BuildPaneText = $paneText; RequireBuildSummary = $true; ExpectErrors = $true }
    Check 'C4 capped read accepted: truncated = true, counts.errors 8 / warnings 4 (the full counts), 5 + 3 rows, rowCap { errorsTotal 8, errorsRead 5, warningsTotal 4, warningsRead 3 }' ($r.accepted -and $r.data.truncated -eq $true -and $r.data.counts.errors -eq 8 -and $r.data.counts.warnings -eq 4 -and @($r.data.errors).Count -eq 5 -and @($r.data.warnings).Count -eq 3 -and $r.data.rowCap.errorsTotal -eq 8 -and $r.data.rowCap.errorsRead -eq 5 -and $r.data.rowCap.warningsTotal -eq 4 -and $r.data.rowCap.warningsRead -eq 3 -and $r.data.rowCap.errorsTruncated -and $r.data.rowCap.warningsTruncated) (J @{ acc = $r.accepted; reason = $r.reason; rowCap = $r.data.rowCap })
    Check 'C4 the pane error line (C0046, in the rows that were NOT read) does not reject the capped read: noted instead' (@($r.data.comRead.notes | Where-Object { $_ -match 'capped' }).Count -eq 1) (J $r.data.comRead.notes)
    Set-Com @{ allCount = 4; errors = @((Row 'a'), (Row 'b')); warnings = @((Row 'w1'), (Row 'w2')) }
    $r = ViaCom @{ MaxRowsPerSeverity = 500 }
    Check 'C5 nothing capped: no rowCap, truncated false' ($r.accepted -and $r.data.truncated -eq $false -and $null -eq $r.data.PSObject.Properties['rowCap']) (J $r.data.truncated)

    # --- H: the verdict of a read whose Error rows were read twice ---
    function LogRow([int]$N) { Row "12/16/2026 9:32:47 PM $N ms | 'PlcTask1' (351): | test $N" '' 0 }
    $old = @(1..7 | ForEach-Object { LogRow $_ })
    $clean = "Generate code...`nBuild complete -- 0 errors, 0 warnings : Ready for download"
    $oneError = "Generate code...`nBuild complete -- 1 errors, 0 warnings"
    $conf = @{ errors = $old; warnings = @((LogRow 8)); allCount = 10; errorsConfirmed = $true; warningsChanged = $false }
    Set-Com $conf
    $r = ViaCom @{ BuildPaneText = $clean; RequireBuildSummary = $true; IncludeMessages = $false; MaxRowsPerSeverity = 500 }
    Check 'H1 7 old runtime Error rows, 0 errors in the summary, Error rows confirmed, sum 8 of 10: accepted, only the warnings are incomplete' ($r.accepted -and $r.data.warningsIncomplete -eq $true -and $r.data.warningsIncompleteReason -match '10' -and $r.data.counts.errors -eq 7) (J $r)
    Check 'H1 only a caller that decides a build asks for the second Error read, 5 s in the Error view, only when it is needed' ($global:ReadConfirm -eq 'True/5000/False') $global:ReadConfirm
    $r = ViaCom @{ BuildPaneText = $oneError; RequireBuildSummary = $true; IncludeMessages = $false }
    Check 'H2 the summary knows 1 compile error, the 7 Error rows are all log rows (the compile error was not read): rejected' (-not $r.accepted -and $r.reason -match '^fewer-errors-than-build-summary') (J $r.reason)
    $r = ViaCom @{ BuildPaneText = $clean; IncludeMessages = $false }
    Check 'H3 confirmed, but the caller is no build: no second Error read asked for; only the Error view decides, so the mismatch only marks the warnings' ($r.accepted -and $r.data.warningsIncomplete -eq $true -and $r.data.warningsIncompleteReason -match '^severity-isolation-mismatch' -and $global:ReadConfirm -eq 'False/0/False') "$($r.reason) $($global:ReadConfirm)"
    Set-Com ($conf + @{ x = 1 }); $global:ComRead.errorsConfirmed = $false
    $r = ViaCom @{ BuildPaneText = $clean; RequireBuildSummary = $true; IncludeMessages = $false }
    Check 'H4 not confirmed, 7 log rows against 0 errors in the summary: accepted, warningsIncomplete (the summary no longer has to equal the Error rows)' ($r.accepted -and $r.data.warningsIncomplete -eq $true -and $r.data.counts.errors -eq 7) (J $r.reason)
    Set-Com @{ errors = $old; warnings = @((LogRow 8)); allCount = 8; errorsConfirmed = $true; warningsChanged = $true; warningsComplete = $false }
    $r = ViaCom @{ BuildPaneText = $clean; RequireBuildSummary = $true; IncludeMessages = $false }
    Check 'H5 the sum fits but the warnings changed while they were read: accepted with warningsIncomplete' ($r.accepted -and $r.data.warningsIncomplete -eq $true) (J $r.data)
    Set-Com @{ errors = @(); warnings = @((LogRow 8)); allCount = 1; errorsConfirmed = $false }
    $r = ViaCom @{ BuildPaneText = $clean; RequireBuildSummary = $true; IncludeMessages = $false; ErrorsStableMs = 5000 }
    Check 'H6 the list never stood still (ErrorsStableMs) and the reader did not confirm the Error rows: rejected even when the sum fits' (-not $r.accepted -and $r.reason -match '^errors-not-confirmed' -and $global:ReadConfirm -eq 'True/5000/True') "$($r.reason) $($global:ReadConfirm)"

    Set-Com @{ errors = @((Row 'Some message without a file' '' 0)); warnings = @((LogRow 8)); allCount = 3; errorsConfirmed = $true }
    $r = ViaCom @{ BuildPaneText = $oneError; RequireBuildSummary = $true; IncludeMessages = $false }
    Check 'H7 the summary knows 1 compile error, the only Error row has no file (and is no log row): it does not stand in for the compile error, rejected' (-not $r.accepted -and $r.reason -match '^fewer-errors-than-build-summary') (J $r.reason)

    # --- D: Get-TcBuildErrors hands the timing of a failed COM read on ---
    & $mod {
        function script:Assert-TcConnection { }
        function script:Get-TcErrorListViaCom {
            [CmdletBinding()] param([bool]$IncludeWarnings, [bool]$IncludeMessages, [int]$MaxMs, [int]$CapMs, [switch]$ExpectErrors, [switch]$ZeroErrorsKnown, [AllowNull()][string]$BuildPaneText, [switch]$RequireBuildSummary, [int]$MaxRowsPerSeverity = 0, [int]$ErrorsStableMs = 0)
            $global:ViaCapSeen = $MaxRowsPerSeverity; $global:ViaStableSeen = $ErrorsStableMs
            $global:ViaComResult
        }
    }
    $comRead = [PSCustomObject]@{ reason = 'timeout'; stage = 'errors'; readMs = 36000; budgetMs = 30000; timing = 'refilters=2 refilterMs=900 rows=0 rowMs=0 sleeps=300 sleepMs=30000'; expected = [PSCustomObject]@{ all = 86; errors = $null; warnings = $null; messages = $null }; rowsRead = 0 }
    $global:ViaComResult = [PSCustomObject]@{ accepted = $false; reason = 'com-read-failed:timeout'; data = $null; partial = $null; comRead = $comRead; elapsedMs = 36000; flagsRestored = $true; errorListCreated = $false; errorListHidden = $true }
    & $mod { $script:TcBuildErrorsNoPaneFallback = $true }
    $r = Get-TcBuildErrors -TimeoutSec 30
    & $mod { $script:TcBuildErrorsNoPaneFallback = $false }
    Check 'D1 ERRORLIST_UNAVAILABLE after a timeout with no rows: data.comRead has the timing and the stage' (-not $r.success -and $r.error.code -eq 'ERRORLIST_UNAVAILABLE' -and $r.data.comRead.timing -match 'sleepMs=30000' -and $r.data.comRead.stage -eq 'errors' -and $r.data.comRead.expected.all -eq 86) (J $r.data)
    Check 'D1 a plain GetBuildErrors reads every row (no cap)' ($global:ViaCapSeen -eq 0) "$($global:ViaCapSeen)"
    & $mod { $script:TcBuildErrorsRowCap = 500; $script:TcBuildErrorsStableMs = 5000; $script:TcBuildErrorsNoPaneFallback = $true }
    $null = Get-TcBuildErrors -TimeoutSec 30
    & $mod { $script:TcBuildErrorsRowCap = 0; $script:TcBuildErrorsStableMs = 0; $script:TcBuildErrorsNoPaneFallback = $false }
    Check 'D2 with the row cap flag (what Get-TcErrorListSummary sets for Build) the cap and the stable time reach Get-TcErrorListViaCom' ($global:ViaCapSeen -eq 500 -and $global:ViaStableSeen -eq 5000) "$($global:ViaCapSeen) $($global:ViaStableSeen)"

    # --- E: Build-TcProject ---
    $sln = Join-Path $stateRoot 'Demo345\Demo345.sln'
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $sln) -Force
    Set-Content -LiteralPath $sln -Value '' -Encoding ASCII
    function BRow([string]$Sev, [string]$Desc, [string]$File = $null, $Line = $null, [string]$Code = $null, [string]$Project = $null) {
        [PSCustomObject]@{ severity = $Sev; code = $Code; description = $Desc; project = $Project; file = $File; line = $Line; column = $null }
    }
    function LogRows([int]$N) { @(1..$N | ForEach-Object { BRow 'Error' "11/6/2026 9:11:28 AM $_ ms | 'PlcTask' (350): | log line $_" }) }
    $c0046 = BRow 'Error' "Identifier 'x' not defined" 'C:\Demo345\plc\POUs\MAIN.TcPOU' 12 'C0046' 'plc'

    & $mod {
        param($s)
        $script:TcSolutionPath = $s
        $script:TcIdeConnected = $true
        $script:UtErrors = @(); $script:UtWarnings = @(); $script:UtLastBuildInfo = 0; $script:UtRowCap = $null
        $script:UtSettle = $null; $script:UtSeen = $null; $script:UtBuildErrorsCalls = 0; $script:UtFail = $null
        function script:Assert-TcConnection { }
        function script:Get-TcSysManager { [PSCustomObject]@{ Mock = $true } }
        function script:Find-TcIdeModalDialog { $null }
        function script:Get-TcSolutionPlatform { [PSCustomObject]@{ platform = 'TwinCAT OS (x64)'; configuration = 'Release'; projectPlatform = 'TwinCAT OS (x64)'; platformSource = 'ActiveConfig' } }
        function script:Get-TcBuildCoverage { @{ configuration = 'Release|TwinCAT OS (x64)'; error = $null; projects = @([PSCustomObject]@{ name = 'plc'; uniqueName = 'Demo345\plc\plc.plcproj'; configuration = 'Release'; platform = 'TwinCAT OS (x64)'; shouldBuild = $true; status = 'pending' }) } }
        function script:Get-TcPlcProjectList { param($SysManager) @([PSCustomObject]@{ name = 'plc'; nodePath = 'TIPC^plc'; projectPath = 'TIPC^plc^plc Project'; adsPort = 851; disabled = $false; projectFile = $null }) }
        function script:Get-TcPlcLoginState { param($SysManager, $Plc) [PSCustomObject]@{ plc = [string]$Plc.name; loggedIn = $null; source = $null; error = 'unit' } }
        function script:Wait-TcErrorListSettled {
            [CmdletBinding()] param([int]$PollMs = 0, [int]$StableMs = 0, [int]$MaxWaitMs = 0, [int]$SampleRows = -1)
            $script:UtWaitCalls++
            if ($null -ne $script:UtSettle) { return $script:UtSettle }
            [PSCustomObject]@{ ok = $true; skipped = $false; settled = $true; reason = ''; error = ''; startCount = 5; endCount = 5; polls = 6; waitedMs = 5000; counts = '5'; newRows = @() }
        }
        function script:Get-TcErrorListRowCount { [CmdletBinding()] param() $script:UtRowCountCalls++; $script:UtOrder += 'count,'; $script:UtCountBefore }
        function script:Get-TcBuildErrors {
            [CmdletBinding()]
            param([switch]$IncludeWarnings, [int]$TimeoutSec = 30, [switch]$ExpectErrors, [switch]$ZeroErrorsKnown, [string]$BuildPaneText, [switch]$RequireBuildSummary, [ValidateSet("Auto", "UIA")][string]$Source)
            $script:UtBuildErrorsCalls++
            $script:UtSeen = @{ TimeoutSec = $TimeoutSec; Cap = $script:TcBuildErrorsRowCap; Stable = $script:TcBuildErrorsStableMs }
            if ($null -ne $script:UtFail) {
                return New-TcResult -Success $false -ErrorMessage "ERRORLIST_UNAVAILABLE: unit ($($script:UtFail.reason))" -ErrorCode 'ERRORLIST_UNAVAILABLE' `
                    -Data ([PSCustomObject]@{ source = 'ErrorList(COM)'; comReason = $script:UtFail.reason; uiaFallback = 'off'; comRead = $script:UtFail.comRead })
            }
            $e = @($script:UtErrors | ForEach-Object { $_.PSObject.Copy() })
            $w = @($script:UtWarnings | ForEach-Object { $_.PSObject.Copy() })
            $cap = $script:UtRowCap
            $data = [PSCustomObject]@{
                counts = [PSCustomObject]@{ errors = $(if ($null -ne $cap) { $cap.errorsTotal } else { $e.Count }); warnings = $(if ($null -ne $cap) { $cap.warningsTotal } else { $w.Count }); messages = 0 }
                errors = $e; warnings = $w; truncated = ($null -ne $cap); source = 'ErrorList(COM)'
            }
            if ($null -ne $cap) { $data | Add-Member -NotePropertyName 'rowCap' -NotePropertyValue $cap }
            if ($script:TcBuildErrorsStableMs -gt 0) { $data | Add-Member -NotePropertyName 'warningsIncomplete' -NotePropertyValue $true; $data | Add-Member -NotePropertyName 'warningsIncompleteReason' -NotePropertyValue 'unit: rows came in'; $data | Add-Member -NotePropertyName 'comRead' -NotePropertyValue ([PSCustomObject]@{ stages = @([PSCustomObject]@{ name = 'confirm-errors' }) }) }
            New-TcResult -Success $true -Data $data
        }
        $sb = [PSCustomObject]@{ Mock = $true; Polls = 0 }
        $sb | Add-Member -MemberType ScriptMethod -Name Build -Value { param($wait) $this.Polls = 0; $script:UtOrder += 'build,' }
        $sb | Add-Member -MemberType ScriptProperty -Name BuildState -Value { $this.Polls++; if ($this.Polls -le 1) { 2 } else { 3 } }
        $sb | Add-Member -MemberType ScriptProperty -Name LastBuildInfo -Value { $script:UtLastBuildInfo }
        function script:Invoke-TcComRetry {
            param([int]$MaxRetries, [string]$OperationName, [int]$TimeoutSec, [scriptblock]$ScriptBlock)
            if ($OperationName -eq 'LastBuildInfo' -and $null -eq $script:UtLastBuildInfo) { throw 'unit: LastBuildInfo not readable' }
            & $ScriptBlock
        }
        $script:TcDte = [PSCustomObject]@{ Solution = [PSCustomObject]@{ SolutionBuild = $sb }; ToolWindows = $null }
    } $sln
    function Set-Scenario($Errors, $Warnings, $LastBuildInfo, $RowCap = $null, $Settle = $null) {
        & $mod { param($e, $w, $l, $c, $s) $script:UtErrors = @($e); $script:UtWarnings = @($w); $script:UtLastBuildInfo = $l; $script:UtRowCap = $c; $script:UtSettle = $s; $script:UtSeen = $null; $script:UtBuildErrorsCalls = 0; $script:UtWaitCalls = 0; $script:UtFail = $null; $script:UtCountBefore = 40; $script:UtOrder = ''
            $script:TcBuildRequiredLocal = @{}
            Remove-Item -Path (Join-Path $env:TCAUTO_STATE_DIR 'build-required.json*') -Force -ErrorAction SilentlyContinue } $Errors $Warnings $LastBuildInfo $RowCap $Settle
    }
    function Get-Seen { & $mod { $script:UtSeen } }
    function Get-Calls { & $mod { $script:UtBuildErrorsCalls } }
    function CapObj([bool]$ErrTrunc, [int]$ErrTotal, [int]$ErrRead, [bool]$WarnTrunc, [int]$WarnTotal, [int]$WarnRead) {
        [PSCustomObject]@{ maxRowsPerSeverity = 500; errorsTruncated = $ErrTrunc; warningsTruncated = $WarnTrunc; errorsTotal = $ErrTotal; warningsTotal = $WarnTotal; errorsRead = $ErrRead; warningsRead = $WarnRead }
    }

    # E1: the list keeps growing for the whole wait -> ERRORLIST_NOT_SETTLED, nothing is read
    $ns = [PSCustomObject]@{ ok = $true; skipped = $false; settled = $false; reason = ''; error = ''; startCount = 40; endCount = 213; polls = 31; waitedMs = 30020; counts = '40,52,67,213'
        newRows = @([PSCustomObject]@{ category = 'runtime'; description = "'PlcTask' (350): | cycle 41"; file = $null; line = 0 }, [PSCustomObject]@{ category = 'build'; description = 'Identifier y not defined'; file = 'MAIN.TcPOU'; line = 7 }) }
    Set-Scenario @() @() 0 $null $ns
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1 list never settles: ERRORLIST_NOT_SETTLED, success false' (-not $r.success -and $r.error.code -eq 'ERRORLIST_NOT_SETTLED') (J $r.error)
    $d = $r.data
    Check 'E1 completeBuild false, codeVerified null (both present), buildSucceeded null' ($d.completeBuild -eq $false -and $null -ne $d.PSObject.Properties['codeVerified'] -and $null -eq $d.codeVerified -and $null -eq $d.buildSucceeded) (J $d)
    Check 'E1 data: startCount 40, endCount 213, newRows with category and text, waitedSec 30' ($d.startCount -eq 40 -and $d.endCount -eq 213 -and @($d.newRows).Count -eq 2 -and $d.newRows[0].category -eq 'runtime' -and $d.newRows[0].text -match 'cycle 41' -and $d.newRows[1].category -eq 'build' -and $d.waitedSec -eq 30) (J $d)
    Check 'E1 review of PR #362: the build window options are reported on this way out as well (data.buildAutoShow)' ($null -ne $d.PSObject.Properties['buildAutoShow'] -and $null -ne $d.buildAutoShow.PSObject.Properties['restored']) (J $d.buildAutoShow)
    Check 'E1 the Error List was not read (Get-TcBuildErrors not called), BUILD_REQUIRED recorded' ((Get-Calls) -eq 0 -and $null -ne $d.buildRequired) "calls=$(Get-Calls) $($d.buildRequired)"
    # the list only grew (a log): the Error rows may still be read, twice and 5 s apart
    $grew = $ns.PSObject.Copy(); $grew | Add-Member -NotePropertyName decreased -NotePropertyValue $false
    $grew | Add-Member -NotePropertyName flagsBefore -NotePropertyValue ([PSCustomObject]@{ errors = $true; warnings = $true; messages = $false })
    Set-Scenario (LogRows 7) @() 0 $null $grew
    $g = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1d never settled, but it only grew: read with ErrorsStableMs 5000, confirmed -> completeBuild true, warnings marked incomplete, errorListSettle.settled false' ($g.success -and $g.data.completeBuild -eq $true -and $g.data.codeVerified -eq $true -and (Get-Seen).Stable -eq 5000 -and @($g.data.warningCodes) -contains 'WARNINGS_INCOMPLETE' -and $g.data.errorListSettle.settled -eq $false) (J @{ ok = $g.success; e = $g.error; codes = $g.data.warningCodes; seen = (Get-Seen) })
    Check 'E1d that success says how the list was read (errorListComRead.stages), the counts of the wait and the count before the build' ($null -ne $g.data.errorListComRead -and @($g.data.errorListComRead.stages)[0].name -eq 'confirm-errors' -and $g.data.errorListSettle.counts -eq '40,52,67,213' -and $g.data.errorListSettle.countBefore -eq 40) (J $g.data.errorListSettle)
    Set-Scenario @($c0046) @() 1 $null $grew
    $g = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1d the same with a compile error in the list: BUILD_FAILED' (-not $g.success -and $g.error.code -eq 'BUILD_FAILED') (J $g.error)
    foreach ($why in 'com-read-failed:count-unstable', 'com-read-failed:timeout', 'errors-not-confirmed: x', 'fewer-errors-than-build-summary: x', 'severity-isolation-mismatch: x') {
        Set-Scenario @() @() 0 $null $grew
        & $mod { param($w) $script:UtFail = @{ reason = $w; comRead = [PSCustomObject]@{ stage = 'confirm-errors'; timing = 'x' } } } $why
        $g = Build-TcProject -WarningAction SilentlyContinue
        Check "E1d never settled and the read gives no proof ($why): ERRORLIST_NOT_SETTLED, success false, with the sampled rows and the reason" (-not $g.success -and $g.error.code -eq 'ERRORLIST_NOT_SETTLED' -and $g.data.completeBuild -eq $false -and $null -eq $g.data.codeVerified -and @($g.data.newRows).Count -eq 2 -and $g.data.errorListFallbackReason -eq $why -and $null -ne $g.data.buildRequired) (J $g)
    }
    Check 'E1d the rows are counted before the build, and the number is reported' ((& $mod { $script:UtOrder }) -eq 'count,build,' -and $g.data.errorListSettle.countBefore -eq 40) (J $g.data.errorListSettle)
    # review B2: "only grew" is no proof when XAE may still be filling the list again, or when the wait could not see the Error rows
    $noErr = $grew.PSObject.Copy(); $noErr.flagsBefore = [PSCustomObject]@{ errors = $false; warnings = $true; messages = $true }
    $noFlags = $grew.PSObject.Copy(); $noFlags.flagsBefore = $null
    foreach ($b2 in @(@('41 rows before the build, 40 at the first Count after it', $grew, 41, 'count-below-before-build'), @('the Errors button is off', $noErr, 40, 'errors-button-off'),
            @('the buttons could not be read', $noFlags, 40, 'buttons-unreadable'), @('the rows before the build could not be counted', $grew, $null, 'count-before-build-unreadable'))) {
        Set-Scenario @() @() 0 $null $b2[1]
        & $mod { param($n) $script:UtCountBefore = $n } $b2[2]
        $g = Build-TcProject -WarningAction SilentlyContinue
        Check "E1f never settled, only grew, but $($b2[0]): not read, ERRORLIST_NOT_SETTLED with the reason, BUILD_REQUIRED" (-not $g.success -and $g.error.code -eq 'ERRORLIST_NOT_SETTLED' -and (Get-Calls) -eq 0 -and $g.data.completeBuild -eq $false -and $null -eq $g.data.codeVerified -and $g.data.errorListFallbackReason -match "^not-read: $($b2[3])" -and $null -ne $g.data.buildRequired) (J $g)
    }
    Set-Scenario @() @() 0
    & $mod { $script:UtCountBefore = $null }
    $g = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1f the same for a list that did settle changes nothing: read, success' ($g.success -and (Get-Calls) -eq 1) (J $g.error)
    $shrunk = $grew.PSObject.Copy(); $shrunk.decreased = $true
    Set-Scenario @() @() 0 $null $shrunk
    $g = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1d the count also went down (XAE still writes the list itself): not read' ($g.error.code -eq 'ERRORLIST_NOT_SETTLED' -and (Get-Calls) -eq 0 -and $g.data.errorListFallbackReason -match '^not-read: count-decreased') (J $g)
    # re #345 round 8 (step 7, 5 of 5, a new IDE, the first build): the user's view (Errors + Warnings) went 202,0,202,0,202,0 for the whole wait;
    # 202 = the build warnings, 0 errors (GetBuildErrors afterwards: E0 / W202). Step 6: 3113,2911,3113,... with 2911 rows before the build.
    # The wait never changes a button, so this is the IDE dropping and putting back the same rows. The count flapping between two
    # levels, the high one coming back the same, the low one not below the rows before the build: read like "only grew" (the Error rows
    # twice, 5 s apart, then 15 s watched). Anything else that went down stays not read.
    function FlapSettle([string]$Counts, [int]$Start, [int]$End) {
        $f = $shrunk.PSObject.Copy(); $f.counts = $Counts; $f.startCount = $Start; $f.endCount = $End; $f.newRows = @(); $f
    }
    Set-Scenario @() @() 0 $null (FlapSettle '202,0,202,0,202,0' 202 0)
    & $mod { $script:UtCountBefore = 0 }
    $g = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1g round 8 step 7: 202,0,202,0,202,0 after a build with 0 rows before: read with ErrorsStableMs 5000, completeBuild true, errorListSettle.flapping' ($g.success -and $g.data.completeBuild -eq $true -and (Get-Calls) -eq 1 -and (Get-Seen).Stable -eq 5000 -and $g.data.errorListSettle.flapping -eq $true) (J @{ s = $g.success; cb = $g.data.completeBuild; err = $g.error; settle = $g.data.errorListSettle; seen = (Get-Seen) })
    Set-Scenario @() @() 0 $null (FlapSettle '3113,2911,3113,2911,3113,2911' 3113 2911)
    & $mod { $script:UtCountBefore = 2911 }
    $g = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1g round 8 step 6 shape: 3113 / 2911 with 2911 before the build: read' ($g.success -and (Get-Calls) -eq 1 -and (Get-Seen).Stable -eq 5000) (J @{ err = $g.error; settle = $g.data.errorListSettle })
    Set-Scenario @($c0046) @() 1 $null (FlapSettle '202,0,202,0' 202 0)
    & $mod { $script:UtCountBefore = 0 }
    $g = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1g flapping with a compile error in the list: read, BUILD_FAILED' (-not $g.success -and $g.error.code -eq 'BUILD_FAILED') (J $g.error)
    foreach ($nf in @(@('202,0,202', 'the high level came back only once'), @('202,0,203,0', 'three levels (the list changed)'), @('202,0,202,1', 'three levels at the low end'))) {
        $parts = @($nf[0] -split ',')
        Set-Scenario @() @() 0 $null (FlapSettle $nf[0] ([int]$parts[0]) ([int]$parts[-1]))
        & $mod { $script:UtCountBefore = 0 }
        $g = Build-TcProject -WarningAction SilentlyContinue
        Check "E1h went down, but $($nf[1]) ($($nf[0])): not read, count-decreased" ($g.error.code -eq 'ERRORLIST_NOT_SETTLED' -and (Get-Calls) -eq 0 -and $g.data.errorListFallbackReason -match '^not-read: count-decreased') (J @{ err = $g.error; fb = $g.data.errorListFallbackReason })
    }
    Set-Scenario @() @() 0 $null (FlapSettle '3113,2911,3113,2911' 3113 2911)
    & $mod { $script:UtCountBefore = 3000 }
    $g = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1h flapping, but the low level is below the rows before the build: not read' ($g.error.code -eq 'ERRORLIST_NOT_SETTLED' -and (Get-Calls) -eq 0) (J @{ err = $g.error; fb = $g.data.errorListFallbackReason })
    $flapNoErr = FlapSettle '202,0,202,0' 202 0; $flapNoErr.flagsBefore = [PSCustomObject]@{ errors = $false; warnings = $true; messages = $true }
    Set-Scenario @() @() 0 $null $flapNoErr
    & $mod { $script:UtCountBefore = 0 }
    $g = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1h flapping, but the Errors button is off: not read' ($g.error.code -eq 'ERRORLIST_NOT_SETTLED' -and (Get-Calls) -eq 0 -and $g.data.errorListFallbackReason -match 'errors-button-off') (J @{ err = $g.error; fb = $g.data.errorListFallbackReason })
    Set-Scenario @() @() 0 $null (FlapSettle '202,0,202,0' 202 0)
    & $mod { $script:UtCountBefore = 0; $script:UtFail = @{ reason = 'errors-not-confirmed: x'; comRead = [PSCustomObject]@{ stage = 'confirm-errors'; timing = 'x' } } }
    $g = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1h flapping and the read gives no proof: ERRORLIST_NOT_SETTLED' (-not $g.success -and $g.error.code -eq 'ERRORLIST_NOT_SETTLED' -and $g.data.completeBuild -eq $false) (J $g.error)
    Set-Scenario @() @() 0 $null $shrunk
    Set-Scenario @() @() 0
    $null = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1d a settled list is read without the second look in time' ((Get-Seen).Stable -eq 0) (J (Get-Seen))
    Check 'E1 the hint: PLC / target keeps writing log, stop it (PlcLogout or Config), run BuildProject again' ($r.error.hint -match 'log' -and $r.error.hint -match 'Exit-TcPlcOnline|PlcLogout' -and $r.error.hint -match 'Build-TcProject|BuildProject') $r.error.hint

    # E1b (real machine 2b, 3 Hz log): the list stood still (settled), then grew while it was read: the row read gave up with count-unstable.
    # That is the same cause as a list that never settles: ERRORLIST_NOT_SETTLED, not "Error List unreadable" with a CODE_NOT_VERIFIED success.
    $unstableRead = [PSCustomObject]@{ reason = 'count-unstable'; stage = 'warnings'; readMs = 17941.7; budgetMs = 59447; timing = 'flagSets=6 counts=15 countMs=6445 refilters=3 refilterMs=1816 rows=725 rowMs=7808 sleeps=7 sleepMs=700'
        expected = [PSCustomObject]@{ all = 221; errors = 7; warnings = $null; messages = $null }; rowsRead = 257 }
    $settledAt202 = [PSCustomObject]@{ ok = $true; skipped = $false; settled = $true; reason = ''; error = ''; startCount = 189; endCount = 202; polls = 8; waitedMs = 12275; counts = '189,191,193,196,198,200,202'
        flagsBefore = [PSCustomObject]@{ errors = $true; warnings = $true; messages = $false }; newRows = @() }
    Set-Scenario @() @() 0 $null $settledAt202
    & $mod { param($f) $script:UtFail = $f } ([PSCustomObject]@{ reason = 'com-read-failed:count-unstable'; comRead = $unstableRead })
    $r = Build-TcProject -WarningAction SilentlyContinue
    $d = $r.data
    Check 'E1b settled, then count-unstable while reading: ERRORLIST_NOT_SETTLED, success false (not a success with CODE_NOT_VERIFIED)' (-not $r.success -and $r.error.code -eq 'ERRORLIST_NOT_SETTLED') (J @{ ok = $r.success; code = $r.error.code })
    Check 'E1b completeBuild false, codeVerified null (present), startCount 189 (the wait), endCount 221 (all rows at the read)' ($d.completeBuild -eq $false -and $null -ne $d.PSObject.Properties['codeVerified'] -and $null -eq $d.codeVerified -and $d.startCount -eq 189 -and $d.endCount -eq 221) (J @{ cb = $d.completeBuild; s = $d.startCount; e = $d.endCount })
    Check 'E1b the hint fits a result without newRows: it says when newRows is empty and what to look at then' (@($d.newRows).Count -eq 0 -and $r.error.hint -match 'newRows \S+ = ' -and $r.error.hint -match 'errorListFallbackReason' -and $r.error.hint -match 'errorListComRead') $r.error.hint
    Check 'E1b data.errorListComRead has stage and timing, the fallback reason is named, the wait carries flagsBefore, BUILD_REQUIRED recorded' ($d.errorListComRead.stage -eq 'warnings' -and $d.errorListComRead.timing -match 'rowMs=7808' -and $d.errorListFallbackReason -eq 'com-read-failed:count-unstable' -and $d.errorListSettle.flagsBefore.messages -eq $false -and $null -ne $d.buildRequired) (J $d.errorListSettle)
    Set-Scenario @() @() 0 $null $settledAt202
    & $mod { param($f) $script:UtFail = $f } ([PSCustomObject]@{ reason = 'com-read-failed:count-changed'; comRead = $unstableRead })
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1b count-changed gives the same answer' (-not $r.success -and $r.error.code -eq 'ERRORLIST_NOT_SETTLED') (J @{ code = $r.error.code })
    # other read failures keep master's behaviour: the build is decided by LastBuildInfo, CODE_NOT_VERIFIED, completeBuild false
    Set-Scenario @() @() 0 $null $settledAt202
    & $mod { param($f) $script:UtFail = $f } ([PSCustomObject]@{ reason = 'com-read-failed:timeout'; comRead = $unstableRead })
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E1c a timeout (not count-*) stays as before: success, errorListError ERRORLIST_UNAVAILABLE, CODE_NOT_VERIFIED, completeBuild false' ($r.success -and $r.data.completeBuild -eq $false -and $r.data.errorListError -eq 'ERRORLIST_UNAVAILABLE' -and @($r.data.warningCodes) -contains 'CODE_NOT_VERIFIED' -and $r.data.errorListComRead.stage -eq 'warnings') (J @{ ok = $r.success; code = $r.error.code; cb = $r.data.completeBuild })

    # E2: settled -> the read gets the 75 s limit and the 500 row cap; clean list -> success as before
    Set-Scenario @() @() 0
    $r = Build-TcProject -WarningAction SilentlyContinue
    $seen = Get-Seen
    Check 'E2 settled list: read with TimeoutSec 75 and row cap 500, build success, completeBuild true' ($r.success -and $r.data.completeBuild -eq $true -and $seen.TimeoutSec -eq 75 -and $seen.Cap -eq 500) (J @{ seen = $seen; ok = $r.success })
    Check 'E2 the wait is reported (errorListSettle.settled)' ($r.data.errorListSettle.settled -eq $true -and $r.data.errorListSettle.waitedMs -eq 5000) (J $r.data.errorListSettle)
    $skipped = [PSCustomObject]@{ ok = $true; skipped = $true; settled = $true; reason = 'no-window'; error = ''; startCount = $null; endCount = $null; polls = 0; waitedMs = 0; counts = ''; newRows = @() }
    Set-Scenario @() @() 0 $null $skipped
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E2b no Error List window (wait skipped): the read goes on as before, no errorListSettle field' ($r.success -and $null -eq $r.data.PSObject.Properties['errorListSettle'] -and (Get-Calls) -eq 1) (J $r.data)
    $failed = [PSCustomObject]@{ ok = $false; skipped = $false; settled = $true; reason = 'com-error'; error = 'busy'; startCount = $null; endCount = $null; polls = 0; waitedMs = 0; counts = ''; newRows = @() }
    Set-Scenario @() @() 0 $null $failed
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E2c the wait itself failed (COM error): not a reason to stop, the read goes on, the error is reported in errorListSettle.error' ($r.success -and (Get-Calls) -eq 1 -and $r.data.errorListSettle.error -match 'com-error: busy') (J $r.data.errorListSettle)

    # E3..E5: the three verdicts of the cap
    # E3: 500 Error rows read, all runtime log rows, more were left -> ERRORLIST_TRUNCATED
    Set-Scenario (LogRows 500) @() 0 (CapObj $true 1300 500 $false 0 0)
    $r = Build-TcProject -WarningAction SilentlyContinue
    $d = $r.data
    Check 'E3 500 Error rows read, all runtime log rows, 1300 in the list: ERRORLIST_TRUNCATED, success false' (-not $r.success -and $r.error.code -eq 'ERRORLIST_TRUNCATED' -and $r.error.message -match '1300') (J $r.error)
    Check 'E3 codeVerified null, completeBuild false, rowCap in data, the log rows in runtimeMessages, BUILD_REQUIRED recorded' ($null -eq $d.codeVerified -and $d.completeBuild -eq $false -and $d.rowCap.errorsTotal -eq 1300 -and @($d.runtimeMessages).Count -eq 500 -and @($d.errorItems).Count -eq 0 -and $null -ne $d.buildRequired) (J @{ cv = $d.codeVerified; cb = $d.completeBuild; rc = $d.rowCap; rm = @($d.runtimeMessages).Count })
    Check 'E3 the hint names the log writer and BuildProject' ($r.error.hint -match 'log' -and $r.error.hint -match 'Build-TcProject|BuildProject') $r.error.hint
    # E3b: LastBuildInfo unreadable: still truncated-only (not a success by default either)
    Set-Scenario (LogRows 500) @() $null (CapObj $true 1300 500 $false 0 0)
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E3b LastBuildInfo unreadable + the same list: ERRORLIST_TRUNCATED as well' (-not $r.success -and $r.error.code -eq 'ERRORLIST_TRUNCATED') (J $r.error)
    # E3c: a build that already failed (LastBuildInfo 1) stays BUILD_FAILED, the cap only adds the fields
    Set-Scenario (LogRows 500) @() 1 (CapObj $true 1300 500 $false 0 0)
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E3c LastBuildInfo 1 (build failed) + 500 log rows: BUILD_FAILED stays (not ERRORLIST_TRUNCATED), rowCap and errorItemsTruncated in data' (-not $r.success -and $r.error.code -eq 'BUILD_FAILED' -and $r.data.errorItemsTruncated -eq $true -and $r.data.rowCap.errorsTotal -eq 1300) (J @{ code = $r.error.code; t = $r.data.errorItemsTruncated })

    # review of PR #362 (B4): 499 log rows and ONE Error row that does not fail a build (TE1200 Static Analysis, a Library Manager row), more rows left
    # unread, LastBuildInfo 0: the unread rows can hold a load error, so this is not proven either (the test used to be 'no Error row at all')
    $sa = BRow 'Error' 'SA0033: unused variable' 'C:\Demo345\plc\POUs\MAIN.TcPOU' 5 'SA0033' 'plc'
    Set-Scenario (@(LogRows 499) + $sa) @() 0 (CapObj $true 1300 500 $false 0 0)
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E3d 499 log rows + 1 static analysis row read, 1300 in the list, LastBuildInfo 0: ERRORLIST_TRUNCATED, completeBuild false' (-not $r.success -and $r.error.code -eq 'ERRORLIST_TRUNCATED' -and $r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified) (J @{ ok = $r.success; code = $r.error.code; cb = $r.data.completeBuild; cv = $r.data.codeVerified })
    $lib = BRow 'Error' "Library 'Tc2_Foo' could not be found" 'Library Manager' 0 $null 'plc'
    Set-Scenario (@(LogRows 499) + $lib) @() 0 (CapObj $true 1300 500 $false 0 0)
    $r = Build-TcProject -WarningAction SilentlyContinue -AllowUnresolvedLibrary
    Check 'E3e 499 log rows + 1 Library Manager row read (AllowUnresolvedLibrary), more left: not complete' ($r.data.completeBuild -ne $true -and $r.data.codeVerified -ne $true) (J @{ ok = $r.success; code = $r.error.code; cb = $r.data.completeBuild; cv = $r.data.codeVerified })

    # E4: a compile error among the rows that were read -> the build failed, those Error rows come back
    Set-Scenario (@(LogRows 499) + $c0046) @() 1 (CapObj $true 900 500 $false 0 0)
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E4 499 log rows + 1 C0046 read, more left, LastBuildInfo 1: BUILD_FAILED, errorItems = the C0046, 499 in runtimeMessages' (-not $r.success -and $r.error.code -eq 'BUILD_FAILED' -and @($r.data.errorItems).Count -eq 1 -and $r.data.errorItems[0].code -eq 'C0046' -and @($r.data.runtimeMessages).Count -eq 499 -and $r.data.errors -eq 1) (J @{ code = $r.error.code; items = @($r.data.errorItems).Count })
    Set-Scenario (@(LogRows 499) + $c0046) @() $null (CapObj $true 900 500 $false 0 0)
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E4b the same with LastBuildInfo unreadable: the Error List decides, BUILD_FAILED (the compile error was read), not ERRORLIST_TRUNCATED' (-not $r.success -and $r.error.code -eq 'BUILD_FAILED' -and $r.data.decidedBy -eq 'ErrorList') (J @{ code = $r.error.code; by = $r.data.decidedBy })

    # E5: fewer than 500 Error rows, only the warnings are capped -> codeVerified as before, only warningItems flagged
    $warns = @(1..500 | ForEach-Object { BRow 'Warning' "unused variable v$_" 'C:\Demo345\plc\POUs\MAIN.TcPOU' $_ 'C0195' 'plc' })
    Set-Scenario @() $warns 0 (CapObj $false 0 0 $true 740 500)
    $r = Build-TcProject -WarningAction SilentlyContinue
    $d = $r.data
    Check 'E5 0 errors, warnings capped (500 of 740): success, codeVerified true, completeBuild true (as before)' ($r.success -and $d.codeVerified -eq $true -and $d.completeBuild -eq $true) (J @{ ok = $r.success; cv = $d.codeVerified; cb = $d.completeBuild })
    Check 'E5 only the warnings are flagged: warningItemsTruncated, rowCap.warningsTotal 740, 500 warning rows, warnings count = the total 740, no errorItemsTruncated' ($d.warningItemsTruncated -eq $true -and $null -eq $d.PSObject.Properties['errorItemsTruncated'] -and $d.rowCap.warningsTotal -eq 740 -and @($d.warningItems).Count -eq 500 -and $d.warnings -eq 740) (J @{ wt = $d.warningItemsTruncated; w = $d.warnings; items = @($d.warningItems).Count })
    # E5b: some Error rows (fewer than the cap), all runtime, none capped -> success as before (the old runtime-log rule, no new code)
    Set-Scenario (LogRows 7) @() 0 (CapObj $false 7 7 $true 740 500)
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check 'E5b 7 runtime Error rows (not capped) + capped warnings: success as before, codeVerified true, not ERRORLIST_TRUNCATED' ($r.success -and $r.data.codeVerified -eq $true -and $r.data.warningItemsTruncated -eq $true) (J @{ ok = $r.success; code = $r.error.code })
}
finally {
    if ((Test-Path -LiteralPath $stateRoot) -and ((Split-Path -Leaf $stateRoot) -like 'tcauto-unit-345-*')) {
        Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
"failed: $fail"
exit $fail
