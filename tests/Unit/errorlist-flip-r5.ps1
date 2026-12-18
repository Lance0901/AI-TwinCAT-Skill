# Unit: re #345 round 5 (measured 2026-12-17, VS2022 + XAE 4026, 60 s after a build every 0.5 s, C:\Temp\tcauto-345-round5 step 3 / step 1):
#   F  the list never stands still: the all-on Count went back and forth until the end of the 60 s and stood still for 5.0 to 17.5 s before it changed
#      again; the load error row of the Error view was missing for up to 7.0 s at a time. A result of the Error rows is taken only after ErrorsObserveMs
#      since the first one, and only when it has every Error row seen in that time.
#   Q  item 4: the all-on Count read 7 twice and then 107 (7 errors + 100 warnings): the Error rows share no row with the warnings that were read whole,
#      so they are not the all-on list and the sum may decide (errorsMayBeAll).
# No IDE: ErrorListComCore.cs is compiled alone and driven with a fake source.
#   powershell.exe -NoProfile -File tests/Unit/errorlist-flip-r5.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 600) { $Detail = $Detail.Substring(0, 600) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}
function J($o) { $o | ConvertTo-Json -Compress -Depth 6 }

$fake = @'

namespace TcAutomation
{
    public sealed class FlipState
    {
        public bool[] Flags = new bool[] { true, true, false };
        public int Errors, Warnings, Messages;
        public bool LoadAtStart;          // the load error row 'E load' is in the Error rows at the first Count
        public int[] ToggleMs = new int[0];   // ... and comes / goes at these times (ms after the first Count)
        public int AllLagViews;           // the first n entries into the all-on view show the Count of the Error rows only
        public bool ShareRow;             // warning row 1 is the same row as error row 1
        public int AllLagUntilMs;         // round 6: the all-on view shows the Error rows only until this time (FUT: 7, 7, 7)
        public int MessagesZeroEntry;     // round 6: in this entry into the messages view (1 = first) the first MessagesZeroCounts Counts are 0 (Polar2: 4, then 0)
        public int MessagesZeroCounts;
        public int HybridAtMs = -1;       // round 6: the first Error row read after this time comes back once with the line of another row (a row read while the list was refilled)
        public int ErrorsLagMs;           // round 6 review: the Error view shows the all-on rows for this long after it was first set (the filter late)
        public int WarningsGrow;          // round 6 review: after a reading of the warning rows one more warning arrives, this many times (WarningsChanged)
        public int Counts, AllViews;
    }

    sealed class FlipSource : IErrorListSource
    {
        readonly FlipState st;
        readonly System.Diagnostics.Stopwatch clock = new System.Diagnostics.Stopwatch();
        System.Collections.Generic.List<ErrorListComRow> shown = new System.Collections.Generic.List<ErrorListComRow>();
        bool wasAll, warningRowsRead, wasMessages;
        int messagesEntries, messagesCalls;
        long errorsViewAt = -1;
        public FlipSource(FlipState s) { st = s; }
        public bool Open(out string caption) { caption = "Error List"; return true; }
        public bool Create(out string caption) { caption = "Error List"; return true; }
        public bool RestoreHidden() { return true; }
        public bool GetFlag(int i) { return st.Flags[i]; }
        public void SetFlag(int i, bool v) { st.Flags[i] = v; }
        static ErrorListComRow Row(string d, int line) { var r = new ErrorListComRow(); r.Description = d; r.Line = line; r.FileName = "C:\\p\\MAIN.TcPOU"; r.Project = "p"; r.Level = 2; return r; }
        bool Load()
        {
            bool on = st.LoadAtStart;
            long t = clock.ElapsedMilliseconds;
            foreach (int x in st.ToggleMs) if (t >= x) on = !on;
            return on;
        }
        public int Count()
        {
            if (!clock.IsRunning) clock.Start();
            st.Counts++;
            bool all = st.Flags[0] && st.Flags[1] && st.Flags[2];
            if (warningRowsRead && st.WarningsGrow > 0) { st.Warnings++; st.WarningsGrow--; }
            warningRowsRead = false;
            if (all && !wasAll) st.AllViews++;
            wasAll = all;
            var e = new System.Collections.Generic.List<ErrorListComRow>();
            for (int i = 1; i <= st.Errors; i++) e.Add(Row("E row " + i, i));
            if (Load()) e.Add(Row("E load", 0));
            shown = new System.Collections.Generic.List<ErrorListComRow>();
            if (all && (st.AllViews <= st.AllLagViews || clock.ElapsedMilliseconds < st.AllLagUntilMs)) { shown.AddRange(e); return shown.Count; }
            bool messagesOnly = !st.Flags[0] && !st.Flags[1] && st.Flags[2];
            if (messagesOnly && !wasMessages) { messagesEntries++; messagesCalls = 0; }
            wasMessages = messagesOnly;
            if (messagesOnly && messagesEntries == st.MessagesZeroEntry && messagesCalls++ < st.MessagesZeroCounts) return 0;
            bool errorsOnly = st.Flags[0] && !st.Flags[1] && !st.Flags[2];
            if (errorsOnly && errorsViewAt < 0) errorsViewAt = clock.ElapsedMilliseconds;
            bool lagging = errorsOnly && clock.ElapsedMilliseconds - errorsViewAt < st.ErrorsLagMs;
            if (st.Flags[0]) shown.AddRange(e);
            if (st.Flags[1] || lagging) for (int i = 1; i <= st.Warnings; i++) shown.Add(st.ShareRow && i == 1 ? Row("E row 1", 1) : Row("W row " + i, 100 + i));
            if (st.Flags[2] || lagging) for (int i = 1; i <= st.Messages; i++) shown.Add(Row("M row " + i, 200 + i));
            return shown.Count;
        }
        bool hybridDone;
        public ErrorListComRow RowAt(int i, bool withLevel)
        {
            if (!st.Flags[0] && st.Flags[1] && !st.Flags[2]) warningRowsRead = true;
            if (st.HybridAtMs >= 0 && !hybridDone && st.Flags[0] && !st.Flags[1] && !st.Flags[2] && clock.ElapsedMilliseconds >= st.HybridAtMs)
            {
                hybridDone = true;
                return Row(shown[i - 1].Description, shown[i - 1].Line + 1000);
            }
            return shown[i - 1];
        }
        public void Dispose() { }
    }

    public static class FlipFakes
    {
        public static ErrorListComResult Read(FlipState st, ErrorListComOptions o) { using (var s = new FlipSource(st)) return ErrorListComCore.Run(s, o, null); }
    }
}
'@
$core = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\Private\ErrorListComCore.cs'))
Add-Type -TypeDefinition ($core + $fake) -ErrorAction Stop

function New-Flip([int]$E, [int]$W, [int]$M, [bool]$LoadAtStart, [int[]]$Toggle) {
    $s = New-Object TcAutomation.FlipState
    $s.Errors = $E; $s.Warnings = $W; $s.Messages = $M; $s.LoadAtStart = $LoadAtStart; $s.ToggleMs = [int[]]@($Toggle)
    $s
}
function Read-Flip($State, [int]$ObserveMs, [int]$MaxMs = 4000, [int]$HoldMs = 0, [switch]$NoWarningRows, [int]$Cap = 0, [switch]$Confirm, [int]$CatchUpMs = 0) {
    $o = New-Object TcAutomation.ErrorListComOptions
    $o.SettleMs = 1; $o.MaxMs = 20000; $o.CapMs = 20000; $o.ReserveMs = 0; $o.RetryMs = 5
    $o.ErrorsMaxMs = $MaxMs; $o.ZeroHoldMs = $HoldMs; $o.ErrorsObserveMs = $ObserveMs
    if ($NoWarningRows) { $o.FetchWarnings = $false }
    $o.MaxRowsPerSeverity = $Cap; $o.ConfirmErrors = [bool]$Confirm; $o.AllCatchUpMs = $CatchUpMs
    [TcAutomation.FlipFakes]::Read($State, $o)
}
function RS($r) { J @{ ok = $r.Ok; reason = $r.Reason; e = $r.ErrorCount; w = $r.WarningCount; all = $r.AllCount; rows = @($r.Errors | ForEach-Object { $_.Description }) -join '|'; seen = $r.ErrorsSeen; went = $r.ErrorsCameAndWent; obs = [int]$r.ErrorsObservedMs; ms = [int]$r.Ms; uncf = $r.ErrorsUnconfirmed; lack = @($r.ErrorsLacking | ForEach-Object { "$($_.Description)@$($_.Line)x$($_.Readings)" }) -join '|' } }
function HasLoad($r) { @($r.Errors | Where-Object { $_.Description -eq 'E load' }).Count -eq 1 }

# --- F: rows that come and go
# F1: the load row is missing at the start, there for 150..400 ms, missing again, and back for good from 1000 ms (the round 5 measurement in small)
$r = Read-Flip (New-Flip 2 3 0 $false @(150, 400, 1000)) -ObserveMs 600
Check 'F1 the load row came and went: the result is taken only with it (3 errors), not from the moment without it' ($r.Ok -and $r.ErrorCount -eq 3 -and (HasLoad $r) -and $r.ErrorsCameAndWent -gt 0 -and $r.Ms -ge 1000) (RS $r)
$r = Read-Flip (New-Flip 2 3 0 $false @(150, 400, 1000)) -ObserveMs 0
Check 'F1b without the watch (ObserveMs 0, the old reading) the moment without the row is taken: this is what F1 prevents' ($r.Ok -and $r.ErrorCount -eq 2 -and -not (HasLoad $r)) (RS $r)
# F2: the load row is there once and never again: no result, list-changing, at the limit of the Error rows
$r = Read-Flip (New-Flip 2 3 0 $false @(150, 400)) -ObserveMs 600 -MaxMs 2000
Check 'F2 a row that came and went for good: not read (list-changing), not 2 errors' (-not $r.Ok -and $r.Reason -eq 'list-changing' -and $r.Ms -ge 1500) (RS $r)
Check 'F2b round 6: errorsLacking names the row that went (E load, line 0) and how many whole readings had it' (@($r.ErrorsLacking).Count -eq 1 -and $r.ErrorsLacking[0].Description -eq 'E load' -and $r.ErrorsLacking[0].Line -eq 0 -and $r.ErrorsLacking[0].Readings -ge 2) (RS $r)
# F3: no Error row at the start (0 held), the load row comes at 200 ms for 300 ms and then from 1200 ms on
$r = Read-Flip (New-Flip 0 3 0 $false @(200, 500, 1200)) -ObserveMs 700 -HoldMs 50
Check 'F3 a list without Error rows for a while, then the load row: not 0 errors, the load row in the end' ($r.Ok -and $r.ErrorCount -eq 1 -and (HasLoad $r)) (RS $r)
$r = Read-Flip (New-Flip 0 3 0 $false @(200, 500)) -ObserveMs 700 -HoldMs 50 -MaxMs 2000
Check 'F3b the load row was there once in the watch time and the list is empty again: not 0 errors, not read' (-not $r.Ok -and $r.Reason -eq 'list-changing') (RS $r)
# F4: a list that stands still: taken after the watch time, every row seen once
$r = Read-Flip (New-Flip 4 3 0 $false @()) -ObserveMs 500
Check 'F4 a still list: 4 errors, after ObserveMs (observed >= 500 ms), seen 4, none came and went' ($r.Ok -and $r.ErrorCount -eq 4 -and $r.ErrorsObservedMs -ge 500 -and $r.ErrorsSeen -eq 4 -and $r.ErrorsCameAndWent -eq 0) (RS $r)
$r = Read-Flip (New-Flip 0 3 0 $false @()) -ObserveMs 500 -HoldMs 50
Check 'F4b a still list without Error rows: 0 errors after the watch time' ($r.Ok -and $r.ErrorCount -eq 0 -and $r.ErrorsObservedMs -ge 500) (RS $r)
# F5: the watch time is longer than the limit of the Error rows: not read (never a result before the watch time is over)
$r = Read-Flip (New-Flip 4 3 0 $false @()) -ObserveMs 3000 -MaxMs 800
Check 'F5 the watch time does not fit into the limit: not read' (-not $r.Ok -and $r.Reason -eq 'list-changing') (RS $r)

# --- Q: item 4, the all-on Count of the first two all-on views shows only the Error rows (FrameworkUnitTest, 1-1: 7, 7, then 107)
$r = Read-Flip (New-Flip 7 100 0 $false @()) -ObserveMs 0
$r = $null
$s = New-Flip 7 100 0 $false @(); $s.AllLagViews = 2
$r = Read-Flip $s -ObserveMs 0
Check 'Q1 all-on 7, 7, then 107; 7 Error rows that share no row with the 100 warnings: read, the sum fits the last all-on count' ($r.Ok -and $r.ErrorCount -eq 7 -and $r.WarningCount -eq 100 -and $r.AllCount -eq 107 -and $r.ErrorCount + $r.WarningCount + $r.MessageCount -eq $r.AllCount) (RS $r)
$s = New-Flip 7 100 0 $false @(); $s.AllLagViews = 2; $s.ShareRow = $true
$r = Read-Flip $s -ObserveMs 0
Check 'Q2 the same, but one warning row equals an Error row: the Error rows may be the all-on list, the sum does not decide (mismatch left to the caller)' ($r.ErrorCount + $r.WarningCount + $r.MessageCount -ne $r.AllCount) (RS $r)
$s = New-Flip 7 100 0 $false @(); $s.AllLagViews = 2
$r = Read-Flip $s -ObserveMs 0 -NoWarningRows
Check 'Q3 the same, warnings only counted (no rows): nothing proves the Error rows are their own, the sum does not decide' ($r.ErrorCount + $r.WarningCount + $r.MessageCount -ne $r.AllCount) (RS $r)

# --- round 6 review item 4: the warnings / messages must be read WHOLE before the Error rows count as their own. Two mutations survived Q1..Q3:
# without "!WarningsComplete" (warnings) and without the message line. ErrorsAreOwnRows is called directly as well: through Run a WarningsComplete of
# false never meets a sum that decides today (why != null ends the round, WarningsChanged makes sumDecides false, a row cap leaves fewer rows than the
# Count), so only a direct call can tell that the flag itself is checked.
$own = [TcAutomation.ErrorListComCore].GetMethod('ErrorsAreOwnRows', [Reflection.BindingFlags]'NonPublic,Static')
function Own($Res) { $opt = New-Object TcAutomation.ErrorListComOptions; [bool]$own.Invoke($null, [object[]]@($Res.psobject.BaseObject, $opt.psobject.BaseObject)) }
function New-Row([string]$D, [int]$Line) { $x = New-Object TcAutomation.ErrorListComRow; $x.Description = $D; $x.Line = $Line; $x.FileName = 'C:\p\MAIN.TcPOU'; $x.Project = 'p'; $x }
function New-Res([int]$E, [int]$W, [int]$M) {
    $x = New-Object TcAutomation.ErrorListComResult
    1..$E | ForEach-Object { $x.Errors.Add((New-Row "E row $_" $_)) }; $x.ErrorCount = $E
    if ($W -gt 0) { 1..$W | ForEach-Object { $x.Warnings.Add((New-Row "W row $_" (100 + $_))) } }; $x.WarningCount = $W; $x.WarningsComplete = $true
    if ($M -gt 0) { 1..$M | ForEach-Object { $x.Messages.Add((New-Row "M row $_" (200 + $_))) } }; $x.MessageCount = $M; $x.MessagesComplete = $true
    $x
}
Check 'Q0 control: 7 Error rows, 100 warnings and 10 messages read whole, no row shared -> own rows' (Own (New-Res 7 100 10)) ''
# Q4: warnings read to the end, but rows arrived during every reading (WarningsChanged)
$s = New-Flip 7 100 0 $false @(); $s.AllLagViews = 2; $s.WarningsGrow = 1000
$r = Read-Flip $s -ObserveMs 0 -Confirm
Check 'Q4 rows arrived while the warnings were read in both rounds (Run, build): WarningsChanged, not complete, the Error rows are not taken as their own' ($r.WarningsChanged -and -not $r.WarningsComplete -and -not (Own $r)) "$(RS $r) changed=$($r.WarningsChanged) complete=$($r.WarningsComplete) confirmed=$($r.ErrorsConfirmed)"
$x = New-Res 7 100 0; $x.WarningsChanged = $true; $x.WarningsComplete = $false
Check 'Q4b every warning row there (Count = rows) but WarningsChanged / not complete -> not own rows (the flag itself is checked)' (-not (Own $x)) ''
# Q5: messages read, but not whole
$s = New-Flip 3 0 10 $false @(); $s.AllLagViews = 2
$r = Read-Flip $s -ObserveMs 0 -Cap 5
Check 'Q5 messages capped (5 of 10 rows): the Error rows may be the all-on list, the sum does not decide' ($r.MessagesTruncated -and -not $r.MessagesComplete -and $r.ErrorCount + $r.WarningCount + $r.MessageCount -ne $r.AllCount) (RS $r)
$x = New-Res 3 0 10; $x.MessagesComplete = $false
Check 'Q5b every message row there (Count = rows) but not complete -> not own rows' (-not (Own $x)) ''

# --- round 6 review item 3 (second point), NOT fixed: the Error view still shows the all-on list at the first result (the filter late). Those warning rows
# are remembered as seen, the Error rows alone lack them, so no result is taken: list-changing (fail closed). Kept like this on purpose: telling a warning
# row of a late filter from an Error row that came and went needs the warning rows (read after the Error rows) or ErrorLevel (always 2 on 4026), and an
# Error row can equal a warning row (Q2) - either could drop an Error row. This pins that it fails closed and never takes the all-on rows as Errors.
$s = New-Flip 3 4 2 $false @(); $s.ErrorsLagMs = 30
$r = Read-Flip $s -ObserveMs 300 -MaxMs 1500
Check 'Q6 the Error view shows the all-on list at the first result, then the 3 Error rows: not read (list-changing), the warning / message rows counted as seen (seen 9)' (-not $r.Ok -and $r.Reason -eq 'list-changing' -and $r.ErrorsSeen -eq 9) (RS $r)
# late for longer than the watch time: the all-on rows are taken as the Error rows (as without the watch): more Error rows, never fewer, and the sum of
# the three views (9 + 4 + 2) does not fit the all-on count 9; since only the Error view decides (re #345) the caller takes the 9 rows and marks the
# warnings incomplete: more Error rows reported, never fewer
$s = New-Flip 3 4 2 $false @(); $s.ErrorsLagMs = 600
$r = Read-Flip $s -ObserveMs 300 -MaxMs 1500
Check 'Q6b late longer than the watch time: no Error row missing (9 >= 3), the sum does not fit the all-on count' ($r.Ok -and $r.ErrorCount -ge 3 -and @($r.Errors | Where-Object { $_.Description -like 'E row *' }).Count -eq 3 -and $r.ErrorCount + $r.WarningCount + $r.MessageCount -ne $r.AllCount) (RS $r)

# --- round 6 (re #345, step 4: 16 / 17 keys seen, 14 rows, the extra keys never again in about 600 readings): one row read once while the list was
# refilled (its line from another row) is no Error row: it is never in two readings in a row the same, so it is not counted as seen
$s = New-Flip 4 3 0 $true @(); $s.HybridAtMs = 150
$r = Read-Flip $s -ObserveMs 600
Check 'R1 a row read wrong once after the first result: read (the 5 real rows), seen 5, the odd key counted as unconfirmed' ($r.Ok -and $r.ErrorCount -eq 5 -and $r.ErrorsSeen -eq 5 -and $r.ErrorsUnconfirmed -eq 1 -and @($r.ErrorsLacking).Count -eq 0 -and @($r.Errors | Where-Object { $_.Line -ge 1000 }).Count -eq 0) (RS $r)
$s = New-Flip 4 3 0 $true @(); $s.HybridAtMs = 0
$r = Read-Flip $s -ObserveMs 600
Check 'R1b the odd row in the very first reading: read, no odd row in the result' ($r.Ok -and $r.ErrorCount -eq 5 -and @($r.Errors | Where-Object { $_.Line -ge 1000 }).Count -eq 0) (RS $r)

# --- round 6 item 2a (Polar2 1-1: all-on 7, 7, 256; messages 4 in the first round, 0 in the second, sum 252 against 256): an all-on Count below the rows
# read is old; a 0 of the messages must last then (ZeroHoldMs), it is not taken from two readings
$s = New-Flip 5 3 4 $false @(); $s.AllLagViews = 2; $s.MessagesZeroEntry = 2; $s.MessagesZeroCounts = 6
$r = Read-Flip $s -ObserveMs 0 -HoldMs 300
Check 'Z1 a false 0 of the messages under an old all-on Count (5 < 5 + 3): held, then 4 read, the sum fits the all-on Count 12' ($r.Ok -and $r.MessageCount -eq 4 -and $r.AllCount -eq 12 -and $r.ErrorCount + $r.WarningCount + $r.MessageCount -eq $r.AllCount) (RS $r)
$s = New-Flip 5 3 0 $false @(); $s.AllLagViews = 2
$r = Read-Flip $s -ObserveMs 0 -HoldMs 300
Check 'Z1b no message at all under the same old all-on Count: 0 after the hold, the sum 8 fits the all-on Count' ($r.Ok -and $r.MessageCount -eq 0 -and $r.AllCount -eq 8) (RS $r)

# --- round 6 item 2b (FUT 1-2: all-on 7, 7, 7 under 7 error + 100 warning rows read whole): the all-on Count is counted again until it equals the sum,
# within AllCatchUpMs; never taken on the sum alone
$s = New-Flip 7 100 0 $false @(); $s.AllLagUntilMs = 1500
$r = Read-Flip $s -ObserveMs 0 -CatchUpMs 5000
Check 'C1 all-on stands on 7 for 1.5 s: counted again until 107, read (7 errors, the sum fits)' ($r.Ok -and $r.ErrorCount -eq 7 -and $r.AllCount -eq 107 -and $r.ErrorCount + $r.WarningCount + $r.MessageCount -eq $r.AllCount) (RS $r)
$s = New-Flip 7 100 0 $false @(); $s.AllLagUntilMs = 60000
$r = Read-Flip $s -ObserveMs 0 -CatchUpMs 1500
Check 'C2 all-on never reaches the sum within the 1.5 s: not taken (the sum does not fit, left to the caller), the wait stays within 1.5 s + a little' ($r.ErrorCount + $r.WarningCount + $r.MessageCount -ne $r.AllCount -and $r.Ms -lt 3500) (RS $r)
$s = New-Flip 7 100 0 $false @(); $s.AllLagUntilMs = 1500
$r = Read-Flip $s -ObserveMs 0 -CatchUpMs 0
Check 'C3 the same without the catch-up (AllCatchUpMs 0, as before): not taken' ($r.ErrorCount + $r.WarningCount + $r.MessageCount -ne $r.AllCount) (RS $r)

"failed: $fail"
exit $fail
