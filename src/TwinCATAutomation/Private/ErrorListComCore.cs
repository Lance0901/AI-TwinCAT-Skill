// The algorithm of the COM Error List read (item 88, review #332 S1 / S3 / S7), independent of EnvDTE: it works on an
// IErrorListSource. ErrorListComReader.cs adapts the IDE's DTE2 to it; tests/Unit/errorlist-com-item88.ps1 compiles this
// file alone and drives it with a fake source (flag restore, busy retry, lagging Count, window not created).
// C# 5 compatible (Add-Type in Windows PowerShell 5.1).
//
// Every read is isolated: one severity per read (ShowErrors only / ShowWarnings only / ShowMessages only), each one
// preceded by an "all three off" step that must show Count = 0 (S3: a Count that has not followed the flag change yet
// would show the previous list; errors and warnings could swap and still add up).
//
// Speed (review of the real-machine report of PR #332, item 2): the first version needed 4.7-5.5 s for 32 rows and 7.0 s for
// 200 rows (VS2022 / XAE 4026, 2026-11-23). What changed: flags are only written when the readback differs (the first
// version wrote all three on every step, about 27 writes per read), the final all-off step before the all-on count is gone
// (the isolation sum check covers it), warnings / messages rows are only fetched when the caller wants them (their COUNT
// still enters the sum check), the per-row ErrorItem reads are Description / FileName / Line / Project (Column is a
// constant 1 and never used, ErrorLevel only where the host has a level table). The time of every kind of call is
// measured in ErrorListComResult.Timing, so the next real-machine run shows where the rest goes.
//
// Where the time goes (measured 2026-11-28, VS2022 17 + XAE 4026, IDE launched hidden, 215 rows, PR #332 round 4 preparation):
// ErrorItems.Count costs 0 ms and getting ErrorItems 5 ms while the flags stay as they are. The first ErrorItems.Count after a
// Show* flag write takes 400-550 ms: the IDE refilters the list then (the write itself is 0-16 ms, sometimes 500 ms when the
// previous refilter is still running), and that first Count already has the new value. A cached ErrorItems object is a snapshot
// (its Count never follows a flag change). So the read time is the number of flag changes, not the number of Count calls:
// Timing reports them as refilters / refilterMs. What this version saves: the Count before the rows (the stable count already
// fetched that ErrorItems), and, when the user has all three buttons on, the final all-on step (the all-on count is read first,
// before any flag is changed, and the restore puts the flags back anyway).
// Rows read before a timeout stay in the result (Partial = true): never an empty list that hides what was read.
//
// #336 (measured 2026-11-29, VS2022 17 + XAE 4026, hidden IDE, 25 / 102 rows): 7 refilters (2.9-3.5 s) of 3.9-4.9 s per read. Every
// isolated read first went to "all off" and waited for Count = 0, then to its own flags: two refilters per severity. The all-off step is
// gone: a severity is reached from the previous isolated state directly (three refilters, the all-on count of the user's view is read
// first). The lag proof moved from the all-off Count to the rows themselves: a read whose Count AND rows equal the previous isolated
// list (a row has one severity, two non-empty severities never share a row) is a Count that has not followed the flags yet and is
// polled again; a lag that stays hidden (empty lists) is caught by the sum check against the all-on count, which now retries the three
// reads once before the caller sees severity-isolation-mismatch. 實測 the lag exists: one read in 21 returned Errors = 0 while 7 error
// rows existed (the all-off Count = 0 itself was the stale value).
//
// Rows that arrive during the read (re #345, measured 2026-12-16 on UmRT, one log row per 7.7 s, about 448 rows: 9 of 10 builds ended in
// severity-isolation-mismatch by ONE row after two full rounds of 8-10 s each). What each check is for:
//   StableCount, SameRows   a Count / list that has not followed the flag change yet
//   two readings the same   the IDE clears the list and fills it again while it is read: ReadTwice (rows without text, index errors, a Count that changes)
//   sum == all-on count     a lag that stayed hidden (a list too short, e.g. empty), and rows that arrived between two reads
// The last one cannot tell a lag from a new row. So when the sum does not fit, the all-on count is read AGAIN:
//   (1) it grew and the sum fits it now: every row that arrived was seen by the read of its severity, nothing is missing. A missed row makes
//       the sum smaller than the new count and cannot be made up by rows that arrive (they raise both). Taken for every caller.
//   (2) ConfirmErrors (a build: success hangs on the Error rows only): the sum lies between the two all-on counts, or the warnings changed
//       while they were read: the Error view is entered a second time, from the all-on view. Same Count and the same rows = the filter
//       was in effect both times and no error row came in between; the difference belongs to the warnings / messages. The second look waits
//       ConfirmMinMs in the Error view first (review of round 3, B1): two looks right after the button change could both be made while the
//       list is still being filtered and lack the same row. What this cannot see: a row missing from the Error view for longer than that.
//       Not the same: one more round, then count-unstable (a log that writes Error rows ends here).
//   (3) anything else: one more round, as before. But an all-on count that is LOWER than the one before ends the read (count-unstable): either
//       the list was cleared / cut, or the count is still the one of the view before (messages only, mostly 0); the next three reads could then
//       all be 0 as well, and 0 + 0 + 0 == 0 would look like a clean list.
// No step relies on WHERE in the list a new row goes.
//
// Deadline (CODING_STANDARDS 1): maxMs is checked BETWEEN source calls (before every row, every poll). One call that
// blocks inside the IDE (modal dialog) cannot be interrupted from here, the same limit as Invoke-TcComRetry; the
// PowerShell caller (Read-TcErrorListCom) runs it inside Invoke-TcComRetry (modal-dialog watchdog, IDE_* classification)
// and under $script:TcComCallDeadline.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace TcAutomation
{
    public sealed class ErrorListComRow
    {
        public int Level;
        public string Description;
        public string FileName;
        public int Line;
        public int Column;           // not read (constant 1 on every row, measured 2026-11-23); stays 0
        public string Project;
    }

    public sealed class ErrorListComOptions
    {
        public int SettleMs = 100;        // poll interval of the Count checks
        public int MaxMs = 7500;          // budget of the fixed work (flags, polls)
        public int CapMs = 0;             // hard cap incl. the per-row extension; 0 = MaxMs (no extension)
        public int PerRowMs = 15;         // budget added per row that is fetched (measured about 12 ms per row, 2026-11-23)
        public int ReserveMs = 700;       // kept free at the end for the flag restore + its readback (#336: the restore ran after the deadline)
        public bool FetchWarnings = true; // false: warnings are only counted (the count still enters the isolation sum)
        public bool FetchMessages = true; // false: messages are only counted
        public bool ReadLevel = true;     // false: ErrorItem.ErrorLevel is not read (Level = 0); true for hosts with a level table
        public bool ConfirmErrors = false; // true (a build): when rows arrive during the read the Error rows are read twice and may stand without the sum check; see the header
        public int ConfirmMinMs = 0;       // how long the Error view must have been shown in the second look before its rows are counted and read
        public bool ConfirmAlways = false; // the second look is always done, also when the sum fits (the list never stood still before the read)
        public int ErrorsMaxMs = 0;        // the Error rows must be read this long after the start at the latest (0 = the cap alone limits it); $script:TcErrorListErrorsMaxMs
        public int RetryMs = 0;            // pause before the list is read again because it was not whole; $script:TcErrorListRetryMs
        public bool ErrorsExpected = false; // the caller knows there are Error rows (a failed check / build): none is never the answer
        public int ZeroHoldMs = 0;         // a list without rows must stay so for so long before it is believed (0 = two readings); $script:TcErrorListZeroHoldMs
        public int ErrorsObserveMs = 0;    // re #345 round 5: after the first result the Error rows are watched this long more; every Error row seen in that time must be in the result; $script:TcErrorListErrorsObserveMs
        public int AllCatchUpMs = 0;       // re #345 round 6: an all-on Count equal to the Error rows and below the sum of the three views is counted again every 500 ms for this long (both rounds together) until it equals the sum; $script:TcErrorListAllCatchUpMs
        public int MaxRowsPerSeverity = 0; // > 0: at most this many rows are fetched per severity (the first ones); the COUNT stays the full one, *Truncated says rows were left (re #345: 500)
    }

    // One step of a read and where its time went (re #345). Ms = Count + rows + flag writes + sleeps + the rest (flag readbacks, open).
    // A repeated step (the three reads are repeated once after a sum mismatch) is a second entry with the same name.
    public sealed class ErrorListComStage
    {
        public string Name;          // 'open' / 'all-count' / 'errors' / 'warnings' / 'messages' / 'recount' / 'confirm-errors' / 'restore'
        public bool Complete;        // false: the read ended in this step (timeout, count-unstable, COM error)
        public double Ms;
        public int Count = -1;       // the last ErrorItems.Count read in this step, also when the step did not end (-1 = none)
        public int RowsRead;         // rows fetched in this step, the repeated passes included
        public int RowPasses;        // how often the rows were read from the first one (> 1: the list changed, or the flags lagged)
        public double RowMs;
        public int Counts;
        public double CountMs;
        public int Refilters;        // the first Count after a flag write; RefilterMs is already inside CountMs
        public double RefilterMs;
        public double FlagSetMs;
        public double SleepMs;
    }

    public sealed class ErrorListComResult
    {
        public bool Ok;
        public string Reason;        // short machine reason when !Ok ('errorlist-create-failed', 'flags-not-set', 'flags-not-effective', 'timeout', 'com-error', ...)
        public string Error;         // exception text when Reason == 'com-error'
        public int HResult;          // COMException HResult (0 when none)
        public string Caption;       // Window.Caption of the Error List window
        public bool Created;         // the Error List window did not exist and this read created it (Lance S7: hidden tab allowed)
        public bool HiddenRestored;  // true when nothing was created, or the created window is hidden / auto-hidden again (read back)
        public bool[] FlagsBefore = new bool[3];   // ShowErrors / ShowWarnings / ShowMessages before the first change
        public bool FlagsRead;       // FlagsBefore holds the user's flags (read here, or passed in by a retry)
        public bool FlagsChanged;    // the first flag change was attempted: the finally block had to restore
        public bool FlagsRestored;   // true when nothing was changed, or the readback equals FlagsBefore
        public bool FlagsMatchBefore;// FlagsAfter (read independently after the restore, twice) equals FlagsBefore
        public bool[] FlagsAfter = new bool[3];    // what the buttons read after the restore (valid when FlagsRead && FlagsChanged)
        public string RestoreNote;   // before / after text when the restore did not read back equal
        public int AllCount;         // ErrorItems.Count with all three flags on (-1 = not reached)
        public int ErrorCount;       // stable ErrorItems.Count under ShowErrors only (-1 = not reached)
        public int WarningCount;     // same for ShowWarnings only
        public int MessageCount;     // same for ShowMessages only
        public bool Partial;         // !Ok but rows were read: Errors / Warnings / Messages hold the rows read so far
        public bool ErrorsComplete;  // every error row was fetched
        public bool WarningsComplete;// every warning row was fetched, or warnings were not asked for (counted only)
        public bool MessagesComplete;// same for messages
        public bool ErrorsConfirmed; // the Error rows were read twice, from two button changes, with the same result (ConfirmErrors); the sum need not fit AllCount then
        public bool OthersUnfinished;// the time was over before the warnings / messages were read: *Complete say which, the three counts were not added up
        public bool WarningsChanged; // rows arrived during every pass over the warnings (ConfirmErrors only): Warnings is what the last pass read, WarningCount the count after it
        public int BlankErrors;      // Error rows that still had no text when the read gave up on them (Reason 'blank-error-rows')
        public int BlankWarnings;    // same for warnings: WarningsComplete is false then, the read goes on
        public int BlankMessages;    // same for messages
        public int BlankSeen;        // the most rows from the first one without text to the end of the list that a pass met, also when all rows were read in the end
        public double BlankWaitMs;   // time spent on reading again because of rows without text, index errors or a list that was cleared
        public int IndexErrors;      // passes over the rows that ended with an index error (the list had become shorter)
        public int FalseZeros;       // how often a Count of 0 did not last (ZeroHoldMs)
        public double ZeroHeldMs;    // time spent on watching a Count of 0
        public double ErrorsObservedMs; // re #345 round 5: from the first result of the Error rows to the one taken (ErrorsObserveMs)
        public int ErrorsSeen;       // Error rows seen in that time (the result has all of them)
        public int ErrorsCameAndWent;// results of the Error rows not taken because an Error row seen before was missing from them
        public List<ErrorListComLackingRow> ErrorsLacking = new List<ErrorListComLackingRow>();   // round 6: at most 5 rows the last result lacked
        public int ErrorsUnconfirmed;// round 6: keys in a whole reading since the first result that were never in two readings in a row the same (not counted as seen)
        public bool ErrorsTruncated;   // the error rows were capped (MaxRowsPerSeverity): ErrorCount is the full count, Errors holds the first rows
        public bool WarningsTruncated; // same for warnings
        public bool MessagesTruncated; // same for messages
        public string Stage;         // where the read was when it ended: 'open' / 'all-count' / 'errors' / 'warnings' / 'messages' / 'recount' / 'done' (a failure shows where the time went)
        public int BudgetMs;         // budget at the end (MaxMs plus the per-row extension)
        public string Timing;        // 'flagSets=12 flagSetMs=... counts=.. countMs=.. rows=.. rowMs=.. sleepMs=.. (ms)'
        public List<ErrorListComStage> Stages = new List<ErrorListComStage>();   // the same time per step, in order; the sum of Ms is the Ms of the read
        public List<ErrorListComRow> Errors = new List<ErrorListComRow>();     // ShowErrors only
        public List<ErrorListComRow> Warnings = new List<ErrorListComRow>();   // ShowWarnings only
        public List<ErrorListComRow> Messages = new List<ErrorListComRow>();   // ShowMessages only
        public double Ms;
    }

    public sealed class ErrorListSettleOptions
    {
        public int PollMs = 1000;       // one Count read per poll
        public int StableMs = 5000;     // the count must not change for this long
        public int MaxWaitMs = 30000;   // give up after this long
        public int SampleRows = 5;      // when it never settles: how many of the rows that came in after the first Count are fetched
        // review of PR #362: a count that dropped to 0 during the wait is XAE clearing the list; it can fill it again much later (measured 2026-12-16:
        // 202 -> 0 for 21.5 s, then 202 again). Such a 0 has to last this long to count as settled; 0 = only StableMs (the old rule)
        public int ZeroAfterDropMs = 0;
    }

    public sealed class ErrorListSettleResult
    {
        public bool Ok;              // false: the wait itself failed (Reason 'com-error'); the caller reads anyway
        public string Reason;        // 'no-window' (nothing to watch, Skipped) / 'com-error'
        public string Error;
        public int HResult;
        public bool Skipped;
        public bool Settled;         // the count stood still for StableMs
        public int StartCount;       // first Count
        public int EndCount;         // last Count
        public int Polls;
        public double WaitedMs;
        public int BusyRetries;      // calls the busy IDE rejected and that were made again
        public string Caption;
        public bool[] FlagsBefore = new bool[3];   // ShowErrors / ShowWarnings / ShowMessages of the user's view while it was counted (read only, never written)
        public bool FlagsRead;
        public bool Decreased;       // a Count was lower than the one before: the list was cleared or rewritten, not only appended to
        public string Counts;        // the distinct counts seen, in order (at most 40)
        public List<ErrorListComRow> NewRows = new List<ErrorListComRow>();   // not settled: the first rows after StartCount (at most SampleRows)
    }

    // Index 0 = Errors, 1 = Warnings, 2 = Messages. Every method may throw COMException.
    public interface IErrorListSource : IDisposable
    {
        // The Error List window if it already exists; false when it does not
        bool Open(out string caption);
        // Creates the Error List window (ToolWindows.ErrorList) WITHOUT Activate / SetFocus / making it visible
        // (S7, Lance: "允許建隱藏分頁,換背景也讀得到"); false when it cannot be created or found afterwards
        bool Create(out string caption);
        // Puts a window that Create made back to hidden / auto-hidden. true only when the readback shows it hidden or
        // auto-hidden (or no window exists); false when it could not be done (reported as is, never assumed)
        bool RestoreHidden();
        bool GetFlag(int index);
        void SetFlag(int index, bool value);
        // ErrorItems.Count; a fresh read of the list, RowAt(1..count) belong to the last Count()
        int Count();
        // withLevel = false: ErrorLevel is not read (one RPC less per row)
        ErrorListComRow RowAt(int index1, bool withLevel);
    }

    // Measures every kind of source call (flag writes, Count, row reads, sleeps) of one Run; the PowerShell result carries it
    // as comRead.timing so a real-machine run shows where the time goes (the first version had no such numbers).
    sealed class TimedSource
    {
        readonly IErrorListSource s;
        public int FlagSets, Counts, Rows, Sleeps, Refilters, RowPasses;
        public double FlagSetMs, CountMs, RowMs, SleepMs, RefilterMs;
        public int LastCount = -1;   // of the current stage
        public int MaxCount = -1;    // the highest Count since it was set to -1 (the second look at the Error rows, PR #362 final review item 1)
        public int BlankSeen;        // see ErrorListComResult
        public double BlankWaitMs, ZeroHeldMs;
        public int IndexErrors, FalseZeros;
        bool dirty;   // a flag was written since the last Count: the next Count pays the refilter
        public readonly Stopwatch Clock = Stopwatch.StartNew();
        readonly List<ErrorListComStage> stages;
        ErrorListComStage stage;     // the open stage: holds the totals at its start until EndStage turns them into differences
        public TimedSource(IErrorListSource source, List<ErrorListComStage> into) { s = source; stages = into; }
        // Ends the open stage as complete and starts the next one
        public void BeginStage(string name)
        {
            EndStage(true);
            stage = new ErrorListComStage();
            stage.Name = name;
            stage.Ms = Clock.Elapsed.TotalMilliseconds;
            stage.RowsRead = Rows; stage.RowPasses = RowPasses; stage.RowMs = RowMs; stage.Counts = Counts; stage.CountMs = CountMs;
            stage.Refilters = Refilters; stage.RefilterMs = RefilterMs; stage.FlagSetMs = FlagSetMs; stage.SleepMs = SleepMs;
            LastCount = -1;
        }
        public void EndStage(bool complete)
        {
            if (stage == null) return;
            stage.Complete = complete;
            stage.Ms = Clock.Elapsed.TotalMilliseconds - stage.Ms;
            stage.Count = LastCount;
            stage.RowsRead = Rows - stage.RowsRead; stage.RowPasses = RowPasses - stage.RowPasses; stage.RowMs = RowMs - stage.RowMs;
            stage.Counts = Counts - stage.Counts; stage.CountMs = CountMs - stage.CountMs;
            stage.Refilters = Refilters - stage.Refilters; stage.RefilterMs = RefilterMs - stage.RefilterMs;
            stage.FlagSetMs = FlagSetMs - stage.FlagSetMs; stage.SleepMs = SleepMs - stage.SleepMs;
            stages.Add(stage);
            stage = null;
        }
        public bool GetFlag(int i) { return s.GetFlag(i); }
        public void SetFlag(int i, bool v)
        {
            var sw = Stopwatch.StartNew();
            try { s.SetFlag(i, v); }
            finally { FlagSets++; FlagSetMs += sw.Elapsed.TotalMilliseconds; dirty = true; }
        }
        public int Count()
        {
            var sw = Stopwatch.StartNew();
            try { LastCount = s.Count(); if (LastCount > MaxCount) MaxCount = LastCount; return LastCount; }
            finally
            {
                double ms = sw.Elapsed.TotalMilliseconds;
                Counts++; CountMs += ms;
                if (dirty) { Refilters++; RefilterMs += ms; dirty = false; }
            }
        }
        public ErrorListComRow RowAt(int i, bool withLevel)
        {
            var sw = Stopwatch.StartNew();
            try { return s.RowAt(i, withLevel); }
            finally { Rows++; RowMs += sw.Elapsed.TotalMilliseconds; }
        }
        public void Sleep(int ms)
        {
            var sw = Stopwatch.StartNew();
            System.Threading.Thread.Sleep(ms);
            Sleeps++; SleepMs += sw.Elapsed.TotalMilliseconds;
        }
        public string Text()
        {
            return "flagSets=" + FlagSets + " flagSetMs=" + (long)FlagSetMs + " counts=" + Counts + " countMs=" + (long)CountMs
                + " refilters=" + Refilters + " refilterMs=" + (long)RefilterMs
                + " rows=" + Rows + " rowMs=" + (long)RowMs + " sleeps=" + Sleeps + " sleepMs=" + (long)SleepMs;
        }
    }

    // re #345 round 5: what the reads of the Error rows have seen since their first result (ErrorsObserveMs). Kept over the second round of a read.
    sealed class ErrorsWatch
    {
        public readonly HashSet<string> Seen = new HashSet<string>();   // keys of two readings in a row that were the same (round 6 review)
        public readonly Dictionary<string, int> Readings = new Dictionary<string, int>();   // whole readings since the first result with the key
        public readonly Dictionary<string, ErrorListComRow> Rows = new Dictionary<string, ErrorListComRow>();
        public List<string> LastLacking = new List<string>();   // the seen keys the last result lacked
        public double FirstAt = -1;
        public int CameAndWent;      // how often a result lacked a row seen before, after one that had them all
        public bool Lacking;
    }

    // re #345 round 6: a row seen in the watch time that the last result lacked (data.comRead.listRefilled.errorsLacking)
    public sealed class ErrorListComLackingRow
    {
        public string Description;
        public string FileName;
        public int Line;
        public string Project;
        public int Readings;         // whole readings since the first result that had it
    }

    public static class ErrorListComCore
    {
        sealed class Budget
        {
            readonly Stopwatch sw = Stopwatch.StartNew();
            long limit;
            readonly long cap;
            readonly long reserve;
            // reserve: the restore of the flags (SetFlags + two readbacks + one settle) runs AFTER the work is over: the work stops
            // that much before the limit, so the whole call ends on the limit and not up to a second after it (#336)
            public Budget(int maxMs, int capMs, int reserveMs)
            {
                limit = maxMs; cap = Math.Max(maxMs, capMs);
                reserve = Math.Max(0, Math.Min((long)reserveMs, (long)maxMs / 2));
            }
            public bool Over { get { return sw.ElapsedMilliseconds > limit - reserve; } }
            // rows that are fetched get time of their own, up to the hard cap (the fixed work stays on MaxMs)
            public void Extend(long ms) { limit = Math.Min(cap, limit + Math.Max(0L, ms)); }
            public double LeftToLimit { get { return Math.Max(0.0, (double)(limit - reserve - sw.ElapsedMilliseconds)); } }
            public double LeftToCap { get { return Math.Max(0.0, (double)(cap - reserve - sw.ElapsedMilliseconds)); } }
            public int Limit { get { return (int)Math.Min((long)int.MaxValue, limit); } }
        }

        sealed class ReasonException : Exception
        {
            public readonly string Reason;
            public ReasonException(string reason) : base(reason) { Reason = reason; }
        }

        // Writes a flag only when the readback differs (a write makes the IDE refilter the list: that is the expensive call),
        // switching ON first, OFF last; then reads all three back and throws flags-not-set when they differ.
        static void SetFlags(TimedSource s, bool e, bool w, bool m)
        {
            bool[] want = new bool[] { e, w, m };
            for (int i = 0; i < 3; i++) if (want[i] && !s.GetFlag(i)) s.SetFlag(i, true);
            for (int i = 0; i < 3; i++) if (!want[i] && s.GetFlag(i)) s.SetFlag(i, false);
            if (s.GetFlag(0) != e || s.GetFlag(1) != w || s.GetFlag(2) != m) throw new ReasonException("flags-not-set");
        }

        static bool Same(bool[] a, bool[] b)
        {
            return a[0] == b[0] && a[1] == b[1] && a[2] == b[2];
        }

        // Count settles a moment after the flags changed: poll until two reads, settleMs apart, agree.
        static int StableCount(TimedSource s, int settleMs, Budget b)
        {
            int prev = -1;
            while (true)
            {
                int c = s.Count();
                if (c == prev) return c;
                prev = c;
                if (b.Over) throw new ReasonException("timeout");
                s.Sleep(settleMs);
            }
        }

        // Count() == 0 is also what the list shows for a moment when the IDE clears it and fills it again (measured 2026-12-17 after CheckAllObjects: 15 of 43
        // counts that were equal twice, 100 ms apart, were 0 with rows in the list). With 'hold' a 0 is taken only after every Count for ZeroHoldMs was 0.
        static int SettledCount(TimedSource s, ErrorListComOptions o, Budget b, bool hold)
        {
            int c = StableCount(s, o.SettleMs, b);
            if (c != 0 || !hold || o.ZeroHoldMs <= 0) return c;
            double start = s.Clock.Elapsed.TotalMilliseconds;
            double from = start;
            try
            {
                while (true)
                {
                    double left = o.ZeroHoldMs - (s.Clock.Elapsed.TotalMilliseconds - from);
                    if (left <= 0) return 0;
                    if (b.Over) throw new ReasonException("timeout");
                    double before = s.Clock.Elapsed.TotalMilliseconds;
                    s.Sleep((int)Math.Max(1.0, Math.Min((double)o.SettleMs, left)));
                    c = s.Count();
                    b.Extend((long)(s.Clock.Elapsed.TotalMilliseconds - before) + 1);
                    if (c == 0) continue;
                    s.FalseZeros++;
                    c = StableCount(s, o.SettleMs, b);
                    if (c != 0) return c;
                    from = s.Clock.Elapsed.TotalMilliseconds;
                }
            }
            finally { s.ZeroHeldMs += s.Clock.Elapsed.TotalMilliseconds - start; }
        }

        // 0x80131508 (COR_E_INDEXOUTOFRANGE, measured: 34 of 92 times right after a new ErrorItems was taken), DISP_E_BADINDEX, and what .NET makes of an index
        // that is too high: the list became shorter than the Count said.
        static bool IsIndexError(Exception ex)
        {
            uint hr = unchecked((uint)ex.HResult);
            return ex is IndexOutOfRangeException || ex is ArgumentException || hr == 0x80131508u || hr == 0x8002000Bu || hr == 0x80131502u || hr == 0x80070057u;
        }

        // One reading of the list: a new ErrorItems (Count takes it), all rows from the first one, the Count of another new ErrorItems.
        // Returns null when that is one whole list, else what was wrong: "blank" (a row without text), "index" (the list was shorter than its Count),
        // "shrunk" / "grew" (the Count after the rows). 'stopAtBlank': nothing after the first empty row is needed, the reading does not count anyway.
        // Rows go into 'into' as they are read: a timeout leaves what was read in the list (Partial), it is not thrown away.
        static string Pass(TimedSource s, List<ErrorListComRow> into, ErrorListComOptions o, Budget b, bool stopAtBlank, out int count)
        {
            count = s.Count();
            into.Clear();
            int fetch = o.MaxRowsPerSeverity > 0 ? Math.Min(count, o.MaxRowsPerSeverity) : count;
            b.Extend((long)fetch * o.PerRowMs);
            s.RowPasses++;
            string wrong = null;
            try
            {
                for (int i = 1; i <= fetch; i++)   // 1-based, inclusive
                {
                    if (b.Over) throw new ReasonException("timeout");
                    var row = s.RowAt(i, o.ReadLevel);
                    into.Add(row);
                    if (!IsBlank(row) || wrong != null) continue;
                    wrong = "blank";
                    s.BlankSeen = Math.Max(s.BlankSeen, fetch - i + 1);
                    if (stopAtBlank) break;
                }
            }
            catch (Exception ex)
            {
                if (!IsIndexError(ex)) throw;
                s.IndexErrors++;
                wrong = "index";
            }
            int after = s.Count();
            if (count == 0 && after > 0) s.FalseZeros++;
            if (wrong != null) return wrong;
            return after == count ? null : (after > count && count > 0 ? "grew" : "shrunk");
        }

        // Reads the list of the view until two readings in a row are whole and the same, row by row. The IDE clears the list and fills it again while it is
        // read, the reading itself seems to start that (measured 2026-12-17, VS2022 + XAE 4026, after CheckAllObjects): the rows of an ErrorItems taken before are
        // empty from one row on and stay empty (129 of 129 second looks at the same object). Read like this, 10 of 10 lists with rows ended with exactly
        // the rows of the reference, after 3.3 s to 15.6 s; a fixed wait before the reading did not help.
        // Returns the reason when 'until' (Clock) or the budget is over first, null when the list was read.
        //   expectRows   the caller knows there are rows: 0 is never the answer
        //   previous     the rows of the view before: a list equal to them is that view, the buttons have not reached the list yet
        //   mayGrow      (warnings / messages of a build) rows that keep arriving end it: changed = true, 'into' is what was read, the count is the one after it
        // Two empty readings in a row are no proof: a Count stood at 0 in 15 of 43 double checks 100 ms apart, with rows in the list. Every reading for
        // zeroHoldMs must be empty (always for the Error rows; for the others when the all-on count leaves rows for them).
        //   watch        (the Error rows, ErrorsObserveMs > 0) re #345 round 5: see Watched
        static string ReadTwice(TimedSource s, List<ErrorListComRow> into, List<ErrorListComRow> previous, ErrorListComOptions o, Budget b, double until, int zeroHoldMs, bool expectRows, bool mayGrow, ErrorsWatch watch, out int count, out int blankLeft, out bool changed)
        {
            changed = false;
            blankLeft = 0;
            count = -1;
            double start = s.Clock.Elapsed.TotalMilliseconds;
            double zeroFrom = -1, trouble = -1;
            int lagged = 0, grew = 0, lastCount = -1, known = -1;   // known: the last Count that was not 0
            List<ErrorListComRow> last = null;
            var best = new List<ErrorListComRow>();
            string wrong = null;
            try
            {
                StableCount(s, o.SettleMs, b);
                while (true)
                {
                    double passFrom = s.Clock.Elapsed.TotalMilliseconds;
                    int blankBefore = s.BlankSeen;
                    s.BlankSeen = 0;
                    try { wrong = Pass(s, into, o, b, true, out count); blankLeft = s.BlankSeen; }
                    finally { s.BlankSeen = Math.Max(s.BlankSeen, blankBefore); }
                    if (count > 0) { known = count; if (zeroFrom >= 0) s.FalseZeros++; }
                    int pause = o.RetryMs;
                    if (wrong == null && count == 0 && !expectRows)
                    {
                        if (zeroFrom < 0) zeroFrom = passFrom;
                        double held = s.Clock.Elapsed.TotalMilliseconds - zeroFrom;
                        if (last != null && last.Count == 0 && held >= zeroHoldMs && Watched(watch, into, o, s)) { s.ZeroHeldMs += held; return null; }
                        last = new List<ErrorListComRow>();
                        wrong = "unproven";
                        pause = o.SettleMs;
                    }
                    else if (wrong == null && count > 0)
                    {
                        zeroFrom = -1;
                        if (previous != null && SameRows(into, previous))
                        {
                            if (lagged++ >= 3) throw new ReasonException("flags-not-effective");
                            last = null;
                            pause = o.SettleMs;
                        }
                        else
                        {
                            // the Count too: with a row cap the rows are only the first ones
                            bool stable = last != null && lastCount == count && SameRows(into, last);
                            // re #345 round 6 (measured 2026-12-17, 0.3 Hz log, step 4): 16 / 17 keys seen with 14 rows on the list, the extra 2..3 never
                            // again in about 600 readings (58 s): a row read while the list was refilled (its fields come from two rows, 4 COM calls per
                            // row) or a warning row for a moment. A key counts as seen only from two readings in a row that were the same.
                            if (watch != null && watch.FirstAt >= 0) { Note(watch, into); if (stable) Remember(watch, into); }
                            if (stable && Watched(watch, into, o, s)) return null;
                            last = new List<ErrorListComRow>(into);
                            lastCount = count;
                            // a short list is read in a few ms: not twice in the same moment
                            pause = (int)Math.Max(0.0, o.SettleMs - (s.Clock.Elapsed.TotalMilliseconds - passFrom));
                        }
                        wrong = "unproven";
                    }
                    else
                    {
                        if (wrong == null) wrong = "none";
                        last = null;
                        zeroFrom = -1;
                        if (trouble < 0) trouble = passFrom;
                        if (wrong == "grew" && ++grew >= 2 && mayGrow && (previous == null || !SameRows(into, previous))) { changed = true; count = s.LastCount; return null; }
                    }
                    if (Filled(into) > Filled(best)) best = new List<ErrorListComRow>(into);
                    if (s.Clock.Elapsed.TotalMilliseconds + pause >= until) break;
                    if (pause > 0) { s.Sleep(pause); b.Extend(pause); }
                }
                // given up. An empty row ended the last reading: one more to the end says how many there are (and which rows have text)
                if (wrong == "blank")
                {
                    int c;
                    if (Pass(s, into, o, b, false, out c) == "blank") { blankLeft = BlankCount(into); known = c; }
                }
                else blankLeft = 0;
            }
            catch (ReasonException ex)
            {
                if (ex.Reason != "timeout") throw;
                if (wrong != "blank") { wrong = grew > 0 ? "grew" : "timeout"; blankLeft = 0; }
            }
            finally
            {
                if (trouble >= 0) s.BlankWaitMs += s.Clock.Elapsed.TotalMilliseconds - trouble;
            }
            if (Filled(best) > Filled(into)) { into.Clear(); into.AddRange(best); }
            if (count <= 0 || wrong == "blank") count = known;
            // a result was there, but the Error rows kept coming and going (or the watch time was not over): not read
            if (watch != null && watch.FirstAt >= 0 && wrong != "blank") return "list-changing";
            switch (wrong)
            {
                case "blank": return "blank-rows";
                case "none": return "expected-errors-none-read";
                case "index": case "shrunk": return "list-changing";
                case "timeout": return "timeout";
                default: return "count-unstable";
            }
        }

        // re #345 round 5 (measured 2026-12-17, VS2022 + XAE 4026, 60 s after a build every 0.5 s): the list never stood still. With the log off, the
        // all-on Count went back and forth between two values (7 / 212, 7 / 8, 8 / 7) until the end of the 60 s, and stood still for 5.0 to 17.5 s seven
        // times before it changed again; the load error row of the Error view was missing for 2.0 to 7.0 s at a time (9 runs, 7 to 24 times each). Two
        // readings in a row that are the same, or a Count that stands still for any time measured, can be the moment without that row.
        // So a result of the Error rows (two readings the same, or 0 held) is taken only when ErrorsObserveMs have passed since the FIRST result and every
        // Error row seen in a whole reading since then is in it: a row that came and went is a row, the result without it is not taken. Rows seen
        // before the first result do not count (the view may still show the list of the view before, the buttons lag); the rows OF the first result do.
        // Round 6 review, not changed: when the Error view still shows the all-on list at the first result, its warning rows count as seen and the read
        // ends in list-changing (fail closed). Telling them from an Error row that came and went needs ErrorLevel (2 on 4026) or the warning rows (read
        // later), and an Error row can equal a warning row: either way an Error row could be dropped. tests/Unit/errorlist-flip-r5.ps1 Q6.
        static bool Watched(ErrorsWatch watch, List<ErrorListComRow> rows, ErrorListComOptions o, TimedSource s)
        {
            if (watch == null || o.ErrorsObserveMs <= 0) return true;
            double now = s.Clock.Elapsed.TotalMilliseconds;
            if (watch.FirstAt < 0) { watch.FirstAt = now; Note(watch, rows); }
            Remember(watch, rows);
            var have = new HashSet<string>();
            foreach (var r in rows) have.Add(Key(r));
            var missing = new List<string>();
            foreach (var k in watch.Seen) if (!have.Contains(k)) missing.Add(k);
            watch.LastLacking = missing;
            bool lacking = missing.Count > 0;
            if (lacking && !watch.Lacking) watch.CameAndWent++;
            watch.Lacking = lacking;
            return !lacking && now - watch.FirstAt >= o.ErrorsObserveMs;
        }

        static void Remember(ErrorsWatch watch, List<ErrorListComRow> rows)
        {
            foreach (var r in rows) if (!IsBlank(r)) watch.Seen.Add(Key(r));
        }

        // every whole reading since the first result: how often each key was there (diagnostics only, it decides nothing)
        static void Note(ErrorsWatch watch, List<ErrorListComRow> rows)
        {
            var once = new HashSet<string>();
            foreach (var r in rows)
            {
                if (IsBlank(r)) continue;
                string k = Key(r);
                if (!once.Add(k)) continue;
                int n;
                watch.Readings.TryGetValue(k, out n);
                watch.Readings[k] = n + 1;
                if (!watch.Rows.ContainsKey(k)) watch.Rows[k] = r;
            }
        }

        static string Key(ErrorListComRow r) { return r.Description + "\u0001" + r.FileName + "\u0001" + r.Line + "\u0001" + r.Project; }

        // re #345 round 5 (item 4): the Error rows share no row with the warnings / messages, which were read whole. Then the Error view did not show the
        // all-on list (the buttons late): that list would have had the warnings in it. Counts without rows prove nothing.
        static bool ErrorsAreOwnRows(ErrorListComResult res, ErrorListComOptions o)
        {
            if (res.ErrorsTruncated || res.Errors.Count != res.ErrorCount) return false;
            if (res.WarningCount > 0 && (!o.FetchWarnings || !res.WarningsComplete || res.Warnings.Count != res.WarningCount)) return false;
            if (res.MessageCount > 0 && (!o.FetchMessages || !res.MessagesComplete || res.Messages.Count != res.MessageCount)) return false;
            var others = new HashSet<string>();
            foreach (var r in res.Warnings) others.Add(Key(r));
            foreach (var r in res.Messages) others.Add(Key(r));
            foreach (var r in res.Errors) if (IsBlank(r) || others.Contains(Key(r))) return false;
            return true;
        }

        static int Filled(List<ErrorListComRow> rows) { return rows.Count - BlankCount(rows); }

        // A row without text was not read, whatever else it has.
        static bool IsBlank(ErrorListComRow r) { return string.IsNullOrWhiteSpace(r.Description); }

        static int BlankCount(List<ErrorListComRow> rows)
        {
            int n = 0;
            foreach (var r in rows) if (IsBlank(r)) n++;
            return n;
        }

        // Two lists with a row without text are never the same: nothing is known about that row.
        static bool SameRows(List<ErrorListComRow> a, List<ErrorListComRow> b)
        {
            if (a.Count != b.Count) return false;
            for (int i = 0; i < a.Count; i++)
                if (IsBlank(a[i]) || IsBlank(b[i]) || a[i].Description != b[i].Description || a[i].FileName != b[i].FileName || a[i].Line != b[i].Line || a[i].Project != b[i].Project) return false;
            return true;
        }

        // One severity whose rows are not wanted: only its count, which still enters the isolation sum check (the sum check is its proof). A Count equal to the
        // one of the view before is polled again, a few times (it may not have followed the buttons yet). -1 = no time left for it.
        static int CountView(TimedSource s, bool w, bool m, int previousCount, ErrorListComOptions o, Budget b, bool holdZero)
        {
            SetFlags(s, false, w, m);
            try
            {
                int c = SettledCount(s, o, b, holdZero);
                for (int poll = 0; poll < 3 && c > 0 && c == previousCount; poll++)
                {
                    s.Sleep(o.SettleMs);
                    c = SettledCount(s, o, b, holdZero);
                }
                return c;
            }
            catch (ReasonException ex)
            {
                if (ex.Reason != "timeout") throw;
                s.EndStage(false);
                return -1;
            }
        }

        // The all-on count after the isolated reads. Lower than 'before': polled a few times more (it may still be the view before), then count-unstable.
        // re #345 round 6 (FUT, measured 2026-12-17): all-on 7, 7, 7 under 7 error + 100 warning rows read whole; round 5 measured the all-on Count standing
        // on 7 for up to 17.5 s before it went to the whole list. The all-on Count is counted again (every 500 ms, while the budget lasts) until it equals
        // the sum: nothing is taken on the sum alone, the caller's check below decides as before.
        static int AllCountCatchUp(TimedSource s, int target, int current, ErrorListComOptions o, Budget b, ref double left)
        {
            const int pollMs = 500;
            int c = current;
            while (c != target && left >= pollMs && b.LeftToLimit > pollMs + 4.0 * o.SettleMs)
            {
                double from = s.Clock.Elapsed.TotalMilliseconds;
                s.Sleep(pollMs);
                c = StableCount(s, o.SettleMs, b);
                left -= s.Clock.Elapsed.TotalMilliseconds - from;
            }
            return c;
        }

        static int AllCountAgain(TimedSource s, int before, ErrorListComOptions o, Budget b)
        {
            int c = SettledCount(s, o, b, before > 0);
            for (int poll = 0; c < before; poll++)
            {
                if (poll >= 3) throw new ReasonException("count-unstable");
                s.Sleep(o.SettleMs);
                c = SettledCount(s, o, b, true);
            }
            return c;
        }

        // The second look at the Error rows: from the all-on view back to errors only, ConfirmMinMs in that view, then the same stable Count and the
        // same rows as before, and the Count still the same one settle interval later. The time runs from the first Count in the view: the IDE
        // filters the list in that call, not when the buttons are written, so a wait before it would prove nothing.
        // PR #362 final review item 1: every Count of the second look counts, the first one and those of the wait too (one at least every 500 ms).
        // No Error row read and a Count that is not 0 (a load error of a flapping list that comes and goes): list-changing, not verified - a new
        // round could meet the moment without that row again. The first Count can also be the all-on list of the view before (the buttons late);
        // that is not told apart from such a row, so it ends the read the same way (fail closed). Error rows read and a Count higher than them:
        // false, as before when the rows differ (the caller reads the Error rows again and has them, or ends count-unstable).
        static bool ErrorsAreTheSame(TimedSource s, List<ErrorListComRow> first, int count, ErrorListComOptions o, Budget b, out int blank)
        {
            blank = 0;
            SetFlags(s, true, false, false);
            s.MaxCount = -1;
            if (o.ConfirmMinMs > 0)
            {
                s.Count();
                double shownAt = s.Clock.Elapsed.TotalMilliseconds;
                for (double left = o.ConfirmMinMs; left > 0; left = o.ConfirmMinMs - (s.Clock.Elapsed.TotalMilliseconds - shownAt))
                {
                    if (b.Over) throw new ReasonException("timeout");
                    if (s.MaxCount > count) return CountWasHigher(count);
                    s.Sleep((int)Math.Max(1.0, Math.Min(500.0, left)));
                    s.Count();
                }
            }
            // the view before may still be shown
            for (int poll = 0; SettledCount(s, o, b, true) != count; poll++)
            {
                if (s.MaxCount > count) return CountWasHigher(count);
                if (poll >= 3) return false;
                s.Sleep(o.SettleMs);
            }
            if (s.MaxCount > count) return CountWasHigher(count);
            if (count == 0) return true;
            // the first look read the list twice, one whole reading that equals it is enough here
            double until = s.Clock.Elapsed.TotalMilliseconds + Math.Min(o.ErrorsMaxMs > 0 ? o.ErrorsMaxMs : double.MaxValue, b.LeftToCap * 0.9);
            var again = new List<ErrorListComRow>();
            while (true)
            {
                int c;
                string wrong = Pass(s, again, o, b, true, out c);
                if (wrong == null && c > 0) { if (!SameRows(first, again)) return false; break; }
                if (wrong == "grew") return false;
                if (s.Clock.Elapsed.TotalMilliseconds >= until)
                {
                    if (wrong != "blank") throw new ReasonException("list-changing");
                    Pass(s, again, o, b, false, out c);
                    blank = Math.Max(1, BlankCount(again));
                    throw new ReasonException("blank-error-rows");
                }
                if (o.RetryMs > 0) { s.Sleep(o.RetryMs); b.Extend(o.RetryMs); }
            }
            s.Sleep(o.SettleMs);
            bool same = s.Count() == count || SettledCount(s, o, b, true) == count;
            if (s.MaxCount > count) return CountWasHigher(count);
            return same;
        }

        // ErrorsAreTheSame saw a Count above the Error rows read (see there)
        static bool CountWasHigher(int count)
        {
            if (count == 0) throw new ReasonException("list-changing");
            return false;
        }

        // RPC_E_CALL_REJECTED / RPC_E_SERVERCALL_RETRYLATER: the IDE is busy (measured 2026-12-17: right after a build). The call is made again until the
        // limit of the wait is over; everything else (a dead IDE) and a call that is still rejected then goes to the caller.
        static T WhileBusy<T>(Func<T> call, Stopwatch sw, ErrorListSettleOptions o, ErrorListSettleResult r)
        {
            while (true)
            {
                try { return call(); }
                catch (COMException ex)
                {
                    uint hr = unchecked((uint)ex.ErrorCode);
                    if ((hr != 0x80010001u && hr != 0x8001010Au) || sw.ElapsedMilliseconds >= o.MaxWaitMs) throw;
                }
                r.BusyRetries++;
                System.Threading.Thread.Sleep((int)Math.Max(1L, Math.Min(Math.Min(250L, (long)o.PollMs), (long)o.MaxWaitMs - sw.ElapsedMilliseconds)));
            }
        }

        // Waits until the row count of the Error List (as the user's view shows it: no flag is touched, so no refilter) has not changed
        // for StableMs, polling every PollMs; gives up after MaxWaitMs (re #345: a PLC / target that keeps writing log rows after the build
        // keeps the list growing, and a row-by-row read of a list that grows never ends). Never throws: a COM failure is Ok = false
        // with the reason, the caller goes on to the read, which reports its own failure.
        public static ErrorListSettleResult WaitSettled(IErrorListSource source, ErrorListSettleOptions o)
        {
            var r = new ErrorListSettleResult();
            var sw = Stopwatch.StartNew();
            var hist = new List<int>();
            try
            {
                string caption = null;
                if (!WhileBusy(() => source.Open(out caption), sw, o, r)) { r.Ok = true; r.Skipped = true; r.Settled = true; r.Reason = "no-window"; return r; }
                r.Caption = caption;
                // the Count below is the count of the user's view: which severities that view shows decides what the wait can see
                try
                {
                    for (int i = 0; i < 3; i++) { int flag = i; r.FlagsBefore[flag] = WhileBusy(() => source.GetFlag(flag), sw, o, r); }
                    r.FlagsRead = true;
                }
                catch (COMException) { }
                int last = WhileBusy(() => source.Count(), sw, o, r);
                r.StartCount = last; r.EndCount = last; r.Polls = 1;
                hist.Add(last);
                // the stable time counts from the first Count that was read (review of PR #362: from the start of the wait, one slow first Count was
                // already 'stable'), and again from a busy retry: nothing is known about the list while the IDE rejected the calls
                long lastChange = sw.ElapsedMilliseconds;
                while (true)
                {
                    long now = sw.ElapsedMilliseconds;
                    long stableFor = (r.Decreased && last == 0 && o.ZeroAfterDropMs > o.StableMs) ? o.ZeroAfterDropMs : o.StableMs;
                    if (now - lastChange >= stableFor) { r.Settled = true; break; }
                    if (now >= o.MaxWaitMs) break;
                    long sleep = Math.Min((long)o.PollMs, (long)o.MaxWaitMs - now);
                    if (sleep > 0) System.Threading.Thread.Sleep((int)sleep);
                    int busyBefore = r.BusyRetries;
                    int c = WhileBusy(() => source.Count(), sw, o, r);
                    r.Polls++;
                    if (r.BusyRetries != busyBefore) lastChange = sw.ElapsedMilliseconds;
                    if (c < last) r.Decreased = true;
                    if (c != last) { last = c; lastChange = sw.ElapsedMilliseconds; if (hist.Count < 40) hist.Add(c); }
                }
                r.EndCount = last;
                r.Ok = true;
                if (!r.Settled && r.EndCount > r.StartCount && o.SampleRows > 0)
                {
                    // the first rows that came in after the build: what is writing (a re-fetched Count first: RowAt belongs to the last Count)
                    try
                    {
                        int c = source.Count();
                        if (c < last) r.Decreased = true;   // review of PR #362: a drop at this Count is a drop too
                        r.EndCount = c;
                        int from = r.StartCount + 1;
                        int to = Math.Min(c, r.StartCount + o.SampleRows);
                        for (int i = from; i <= to; i++) r.NewRows.Add(source.RowAt(i, true));
                    }
                    catch (Exception) { }
                }
            }
            catch (COMException ex) { r.Ok = false; r.Reason = "com-error"; r.Error = ex.Message; r.HResult = ex.ErrorCode; }
            catch (Exception ex) { r.Ok = false; r.Reason = "com-error"; r.Error = ex.GetType().Name + ": " + ex.Message; r.HResult = ex.HResult; }
            finally
            {
                r.WaitedMs = sw.Elapsed.TotalMilliseconds;
                r.Counts = string.Join(",", hist.ConvertAll(x => x.ToString()).ToArray());
            }
            return r;
        }

        public static ErrorListComResult Run(IErrorListSource source, int settleMs, int maxMs, bool[] originalFlags)
        {
            var o = new ErrorListComOptions();
            o.SettleMs = settleMs;
            o.MaxMs = maxMs;
            return Run(source, o, originalFlags);
        }

        // originalFlags: null on the first call. A retry (the caller got RPC_E_CALL_REJECTED) passes the flags of the
        //   FIRST call, so the user's view is never read from a state this helper changed (review #332 S1).
        public static ErrorListComResult Run(IErrorListSource source, ErrorListComOptions o, bool[] originalFlags)
        {
            var res = new ErrorListComResult();
            var s = new TimedSource(source, res.Stages);
            s.BeginStage("open");
            res.Stage = "open";
            res.FlagsRestored = true;   // nothing is changed until the first flag change
            res.FlagsMatchBefore = true;
            res.HiddenRestored = true;  // nothing is created until Create
            res.AllCount = -1; res.ErrorCount = -1; res.WarningCount = -1; res.MessageCount = -1;
            bool createAttempted = false;
            var budget = new Budget(o.MaxMs, o.CapMs, o.ReserveMs);
            try
            {
                string caption;
                if (!source.Open(out caption))
                {
                    // S7 (Lance: hidden tab allowed): create it, never Activate / SetFocus; hidden again in finally
                    createAttempted = true;
                    res.HiddenRestored = false;   // until the readback says otherwise
                    if (!source.Create(out caption)) { res.Reason = "errorlist-create-failed"; return res; }
                    res.Created = true;
                }
                res.Caption = caption;
                if (originalFlags != null && originalFlags.Length == 3)
                {
                    res.FlagsBefore[0] = originalFlags[0];
                    res.FlagsBefore[1] = originalFlags[1];
                    res.FlagsBefore[2] = originalFlags[2];
                }
                else
                {
                    res.FlagsBefore[0] = s.GetFlag(0);
                    res.FlagsBefore[1] = s.GetFlag(1);
                    res.FlagsBefore[2] = s.GetFlag(2);
                }
                res.FlagsRead = true;
                res.FlagsRestored = true;   // until the first change
                res.Stage = "all-count"; s.BeginStage(res.Stage);

                // The all-on count of the user's view is the reference of the sum check. Already all on (the default view): read
                // now, before any change; otherwise the flags are set all on first.
                bool allOnBefore = res.FlagsBefore[0] && res.FlagsBefore[1] && res.FlagsBefore[2];
                if (!allOnBefore) { res.FlagsChanged = true; SetFlags(s, true, true, true); }
                res.AllCount = StableCount(s, o.SettleMs, budget);

                res.FlagsChanged = true;
                // three isolated reads, one severity each, no all-off step between them (#336). When the three counts do not add up
                // to the all-on count (a Count that lagged, or a row that arrived during the read) see the header: second all-on count,
                // second look at the Error rows (build), else one more round; a second mismatch is left to the caller (severity-isolation-mismatch).
                double errorsUntil = Math.Min(o.ErrorsMaxMs > 0 ? o.ErrorsMaxMs : double.MaxValue, s.Clock.Elapsed.TotalMilliseconds + budget.LeftToCap * 5 / 6);
                double othersUntil = s.Clock.Elapsed.TotalMilliseconds + budget.LeftToCap * 0.9;   // the rest: the sum check
                var errorsWatch = o.ErrorsObserveMs > 0 ? new ErrorsWatch() : null;   // over both rounds
                double catchUpLeft = o.AllCatchUpMs;   // over both rounds
                for (int pass = 0; pass < 2; pass++)
                {
                    res.Errors.Clear(); res.Warnings.Clear(); res.Messages.Clear();
                    res.ErrorsComplete = false; res.WarningsComplete = false; res.MessagesComplete = false;
                    res.Stage = "errors"; s.BeginStage(res.Stage);
                    int blankLeft;
                    bool ignored;
                    SetFlags(s, true, false, false);
                    string why = ReadTwice(s, res.Errors, null, o, budget, errorsUntil, o.ZeroHoldMs, o.ErrorsExpected, false, errorsWatch, out res.ErrorCount, out blankLeft, out ignored);
                    res.BlankErrors = blankLeft;
                    if (errorsWatch != null)
                    {
                        res.ErrorsSeen = errorsWatch.Seen.Count;
                        res.ErrorsCameAndWent = errorsWatch.CameAndWent;
                        res.ErrorsLacking.Clear();
                        foreach (var k in errorsWatch.LastLacking)
                        {
                            if (res.ErrorsLacking.Count >= 5) break;
                            ErrorListComRow row;
                            if (!errorsWatch.Rows.TryGetValue(k, out row)) continue;
                            int n;
                            errorsWatch.Readings.TryGetValue(k, out n);
                            res.ErrorsLacking.Add(new ErrorListComLackingRow { Description = row.Description, FileName = row.FileName, Line = row.Line, Project = row.Project, Readings = n });
                        }
                        int unconfirmed = 0;
                        foreach (var k in errorsWatch.Readings.Keys) if (!errorsWatch.Seen.Contains(k)) unconfirmed++;
                        res.ErrorsUnconfirmed = unconfirmed;
                        res.ErrorsObservedMs = errorsWatch.FirstAt < 0 ? 0 : s.Clock.Elapsed.TotalMilliseconds - errorsWatch.FirstAt;
                    }
                    res.ErrorsTruncated = o.MaxRowsPerSeverity > 0 && res.ErrorCount > o.MaxRowsPerSeverity;
                    if (why != null) throw new ReasonException(why == "blank-rows" ? "blank-error-rows" : why);
                    res.ErrorsComplete = !res.ErrorsTruncated;
                    // The Error rows are read. The other two get the time that is left; what is not read of them is said (*Complete) and does not end the read.
                    res.WarningsChanged = false; res.OthersUnfinished = false;
                    bool messagesChanged = false;
                    res.Stage = "warnings"; s.BeginStage(res.Stage);
                    // rows are left for the two other views: their Count of 0 must last. re #345 round 6 (Polar2, 1-1: all-on 7 under 152 error rows, the
                    // messages counted 4 and then 0, sum 252 against 256): an all-on Count BELOW the rows read is old, it proves nothing is left: hold the 0 too
                    bool more = res.AllCount != res.ErrorCount;
                    if (!o.FetchWarnings) { res.WarningCount = CountView(s, true, false, res.ErrorCount, o, budget, more); res.WarningsComplete = res.WarningCount >= 0; if (!res.WarningsComplete) res.OthersUnfinished = true; }
                    else
                    {
                        SetFlags(s, false, true, false);
                        why = ReadTwice(s, res.Warnings, res.Errors, o, budget, othersUntil, more ? o.ZeroHoldMs : 0, false, o.ConfirmErrors, null, out res.WarningCount, out res.BlankWarnings, out res.WarningsChanged);
                        res.WarningsTruncated = o.MaxRowsPerSeverity > 0 && res.WarningCount > o.MaxRowsPerSeverity;
                        res.WarningsComplete = why == null && !res.WarningsTruncated && !res.WarningsChanged;
                        if (why != null) { res.OthersUnfinished = true; s.EndStage(false); }
                    }
                    res.Stage = "messages"; s.BeginStage(res.Stage);
                    more = res.AllCount != res.ErrorCount + res.WarningCount;
                    if (!o.FetchMessages) { res.MessageCount = CountView(s, false, true, res.WarningCount, o, budget, more); res.MessagesComplete = res.MessageCount >= 0; if (!res.MessagesComplete) res.OthersUnfinished = true; }
                    else
                    {
                        SetFlags(s, false, false, true);
                        why = ReadTwice(s, res.Messages, o.FetchWarnings ? res.Warnings : null, o, budget, othersUntil, more ? o.ZeroHoldMs : 0, false, o.ConfirmErrors, null, out res.MessageCount, out res.BlankMessages, out messagesChanged);
                        res.MessagesTruncated = o.MaxRowsPerSeverity > 0 && res.MessageCount > o.MaxRowsPerSeverity;
                        res.MessagesComplete = why == null && !res.MessagesTruncated && !messagesChanged;
                        if (why != null) { res.OthersUnfinished = true; s.EndStage(false); }
                    }
                    if (res.OthersUnfinished && !o.ConfirmAlways) break;   // no sum to check
                    int sum = res.ErrorCount + res.WarningCount + res.MessageCount;
                    // false: the sum alone is no proof (rows arrived while the warnings were read, or the list never stood still before)
                    bool sumDecides = !res.WarningsChanged && !messagesChanged && !o.ConfirmAlways;
                    if (sumDecides && sum == res.AllCount && (sum > 0 || o.ZeroHoldMs <= 0)) break;
                    if (sumDecides && sum == 0 && res.AllCount == 0)
                    {
                        // 0 + 0 + 0 == 0 proves nothing: each Count can have met the moment in which the list was cleared. All three on, and 0 has to last.
                        res.Stage = "recount"; s.BeginStage(res.Stage);
                        SetFlags(s, true, true, true);
                        res.AllCount = SettledCount(s, o, budget, true);
                        if (res.AllCount == 0 || pass == 1) break;   // pass 1 with rows: the caller sees the mismatch
                        continue;
                    }
                    res.Stage = "recount"; s.BeginStage(res.Stage);
                    SetFlags(s, true, true, true);
                    int all = AllCountAgain(s, res.AllCount, o, budget);
                    if (sumDecides && catchUpLeft > 0 && all == res.ErrorCount && all < sum) all = AllCountCatchUp(s, sum, all, o, budget, ref catchUpLeft);
                    // as many Error rows as the all-on view had before: that can be the all-on list itself (the filter was late), not taken by the sum
                    // re #345 round 5 (item 4, measured 2026-12-17: all-on count 7 twice, then 107 = 7 errors + 100 warnings): unless the Error rows share no row
                    // with the warnings and messages that were read whole (ErrorsAreOwnRows): then they are not the all-on list
                    bool errorsMayBeAll = res.ErrorCount > 0 && res.ErrorCount == res.AllCount && !ErrorsAreOwnRows(res, o);
                    if (sumDecides && !errorsMayBeAll && all > res.AllCount && sum == all) { res.AllCount = all; break; }
                    bool looked = o.ConfirmErrors && !res.ErrorsTruncated && res.AllCount <= sum && sum <= all;
                    if (looked)
                    {
                        res.Stage = "confirm-errors"; s.BeginStage(res.Stage);
                        if (ErrorsAreTheSame(s, res.Errors, res.ErrorCount, o, budget, out res.BlankErrors)) { res.ErrorsConfirmed = true; res.AllCount = all; break; }
                    }
                    if (pass == 1)
                    {
                        // a sum that fits by chance must not look like a proof to the caller
                        if (looked || !sumDecides) throw new ReasonException("count-unstable");
                        break;   // AllCount stays the count before this round: the caller sees the mismatch
                    }
                    if (looked)
                    {
                        res.Stage = "recount"; s.BeginStage(res.Stage);
                        SetFlags(s, true, true, true);
                        all = AllCountAgain(s, all, o, budget);
                    }
                    res.AllCount = all;
                }
                res.Ok = true;
                res.Stage = "done";
            }
            catch (ReasonException ex) { res.Ok = false; res.Reason = ex.Reason; }
            catch (COMException ex) { res.Ok = false; res.Reason = "com-error"; res.Error = ex.Message; res.HResult = ex.ErrorCode; }
            catch (InvalidCastException ex) { res.Ok = false; res.Reason = "com-error"; res.Error = ex.Message; res.HResult = ex.HResult; }
            catch (Exception ex) { res.Ok = false; res.Reason = "com-error"; res.Error = ex.GetType().Name + ": " + ex.Message; res.HResult = ex.HResult; }
            finally
            {
                // res.Stage stays the step the read ended in; the restore has its own entry (it runs after the work, also after a timeout)
                s.EndStage(res.Ok);
                s.BeginStage("restore");
                if (res.FlagsRead && res.FlagsChanged)
                {
                    // put the user's flags back: a few tries, the IDE can be busy right after the read
                    bool applied = false;
                    for (int attempt = 0; attempt < 3 && !applied; attempt++)
                    {
                        try
                        {
                            SetFlags(s, res.FlagsBefore[0], res.FlagsBefore[1], res.FlagsBefore[2]);
                            applied = true;
                        }
                        catch (Exception) { s.Sleep(200); }
                    }
                    // PR #332 real-machine report item 5: a restore is proven by its own readback, not by the writes not throwing.
                    // Read the three buttons again, wait one settle interval and read them again: both reads must equal what the
                    // user had (a button that jumps back after the write is caught by the second read).
                    bool match = false;
                    try
                    {
                        bool[] a = new bool[] { s.GetFlag(0), s.GetFlag(1), s.GetFlag(2) };
                        match = Same(a, res.FlagsBefore);
                        if (match)
                        {
                            s.Sleep(o.SettleMs);
                            a = new bool[] { s.GetFlag(0), s.GetFlag(1), s.GetFlag(2) };
                            match = Same(a, res.FlagsBefore);
                        }
                        res.FlagsAfter = a;
                    }
                    catch (Exception) { match = false; }
                    res.FlagsMatchBefore = match;
                    res.FlagsRestored = applied && match;
                    if (!res.FlagsRestored)
                    {
                        res.RestoreNote = "Errors / Warnings / Messages buttons before the read = "
                            + res.FlagsBefore[0] + "/" + res.FlagsBefore[1] + "/" + res.FlagsBefore[2]
                            + ", after the restore = " + res.FlagsAfter[0] + "/" + res.FlagsAfter[1] + "/" + res.FlagsAfter[2]
                            + (applied ? "" : " (the write did not complete)");
                    }
                }
                if (createAttempted)
                {
                    // after the flags are back: hide what this read created; the readback decides, never the call
                    bool hidden = false;
                    for (int attempt = 0; attempt < 3 && !hidden; attempt++)
                    {
                        try { hidden = source.RestoreHidden(); }
                        catch (Exception) { }
                        if (!hidden) s.Sleep(200);
                    }
                    res.HiddenRestored = hidden;
                }
                res.Partial = !res.Ok && (res.Errors.Count + res.Warnings.Count + res.Messages.Count) > 0;
                res.BudgetMs = budget.Limit;
                s.EndStage(true);
                res.BlankSeen = s.BlankSeen;
                res.BlankWaitMs = s.BlankWaitMs;
                res.IndexErrors = s.IndexErrors;
                res.FalseZeros = s.FalseZeros;
                res.ZeroHeldMs = s.ZeroHeldMs;
                res.Timing = s.Text();
                res.Ms = s.Clock.Elapsed.TotalMilliseconds;
            }
            return res;
        }
    }
}
