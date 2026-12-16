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
//   Count after the rows    the list changed while its rows were read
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
        public bool WarningsChanged; // rows arrived during every pass over the warnings (ConfirmErrors only): Warnings is what the last pass read, WarningCount the count after it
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
            try { LastCount = s.Count(); return LastCount; }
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

        // Rows go into 'into' as they are read: a timeout leaves what was read in the list (Partial), it is not thrown away.
        // The rows belong to the ErrorItems of the last Count (StableCount just read it twice equal): no Count before the rows.
        // Returns true when the rows were capped (count > MaxRowsPerSeverity): only the first MaxRowsPerSeverity rows are fetched.
        static bool ReadRows(TimedSource s, int count, List<ErrorListComRow> into, ErrorListComOptions o, Budget b)
        {
            int fetch = count;
            bool capped = o.MaxRowsPerSeverity > 0 && count > o.MaxRowsPerSeverity;
            if (capped) fetch = o.MaxRowsPerSeverity;
            b.Extend((long)fetch * o.PerRowMs);
            s.RowPasses++;
            for (int i = 1; i <= fetch; i++)   // 1-based, inclusive
            {
                if (b.Over) throw new ReasonException("timeout");
                into.Add(s.RowAt(i, o.ReadLevel));
            }
            // the list must not have changed while it was being read
            if (s.Count() != count) throw new ReasonException("count-changed");
            return capped;
        }

        static bool SameRows(List<ErrorListComRow> a, List<ErrorListComRow> b)
        {
            if (a.Count != b.Count) return false;
            for (int i = 0; i < a.Count; i++)
                if (a[i].Description != b[i].Description || a[i].FileName != b[i].FileName || a[i].Line != b[i].Line || a[i].Project != b[i].Project) return false;
            return true;
        }

        // Returns the stable count under the given flags; fetches the rows only when 'fetch' (otherwise they are only counted:
        // the count still enters the isolation sum check). 'previous' = the rows of the isolated read before this one (null for
        // the first): a non-empty list equal to it is the previous severity's Count that has not followed the flags yet.
        // A count that is not fetched gets no row proof (the sum check is its proof).
        // 'mayGrow' (warnings of a build): rows that arrive during the second pass too do not start a third one; the rows read so far and the
        // new count are returned with changed = true.
        static int ReadWithFlags(TimedSource s, bool e, bool w, bool m, bool fetch, List<ErrorListComRow> into, List<ErrorListComRow> previous, int previousCount, ErrorListComOptions o, Budget b, bool mayGrow, out bool truncated, out bool changed)
        {
            truncated = false;
            changed = false;
            SetFlags(s, e, w, m);
            int laggedPolls = 0;
            for (int attempt = 0; attempt < 3; attempt++)
            {
                int c = StableCount(s, o.SettleMs, b);
                if (!fetch)
                {
                    // not fetched: a Count equal to the previous non-empty one is polled again, a few times
                    if (previous != null && c > 0 && c == previousCount && laggedPolls < 3) { laggedPolls++; s.Sleep(o.SettleMs); attempt--; continue; }
                    return c;
                }
                into.Clear();
                try { truncated = ReadRows(s, c, into, o, b); }
                catch (ReasonException ex)
                {
                    if (ex.Reason != "count-changed") throw;
                    if (!mayGrow || attempt < 1 || s.LastCount <= c) continue;
                    if (previous != null && c > 0 && SameRows(into, previous)) continue;   // the list of the severity before: no reading of this one
                    changed = true;
                    truncated = o.MaxRowsPerSeverity > 0 && s.LastCount > o.MaxRowsPerSeverity;
                    return s.LastCount;
                }
                if (previous != null && c > 0 && into.Count == previous.Count && SameRows(into, previous))
                {
                    if (laggedPolls++ >= 3) throw new ReasonException("flags-not-effective");
                    s.Sleep(o.SettleMs);
                    attempt--;
                    continue;
                }
                return c;
            }
            throw new ReasonException("count-unstable");
        }

        // The all-on count after the isolated reads. Lower than 'before': polled a few times more (it may still be the view before), then count-unstable.
        static int AllCountAgain(TimedSource s, int before, ErrorListComOptions o, Budget b)
        {
            int c = StableCount(s, o.SettleMs, b);
            for (int poll = 0; c < before; poll++)
            {
                if (poll >= 3) throw new ReasonException("count-unstable");
                s.Sleep(o.SettleMs);
                c = StableCount(s, o.SettleMs, b);
            }
            return c;
        }

        // The second look at the Error rows: from the all-on view back to errors only, ConfirmMinMs in that view, then the same stable Count and the
        // same rows as before, and the Count still the same one settle interval later. The time runs from the first Count in the view: the IDE
        // filters the list in that call, not when the buttons are written, so a wait before it would prove nothing.
        static bool ErrorsAreTheSame(TimedSource s, List<ErrorListComRow> first, int count, ErrorListComOptions o, Budget b)
        {
            SetFlags(s, true, false, false);
            if (o.ConfirmMinMs > 0)
            {
                s.Count();
                double shownAt = s.Clock.Elapsed.TotalMilliseconds;
                for (double left = o.ConfirmMinMs; left > 0; left = o.ConfirmMinMs - (s.Clock.Elapsed.TotalMilliseconds - shownAt))
                {
                    if (b.Over) throw new ReasonException("timeout");
                    s.Sleep((int)Math.Max(1.0, Math.Min(500.0, left)));
                }
            }
            for (int poll = 0; StableCount(s, o.SettleMs, b) != count; poll++)   // the view before may still be shown
            {
                if (poll >= 3) return false;
                s.Sleep(o.SettleMs);
            }
            var again = new List<ErrorListComRow>();
            try { ReadRows(s, count, again, o, b); }
            catch (ReasonException ex) { if (ex.Reason != "count-changed") throw; return false; }
            if (!SameRows(first, again)) return false;
            s.Sleep(o.SettleMs);
            return s.Count() == count;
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
                string caption;
                if (!source.Open(out caption)) { r.Ok = true; r.Skipped = true; r.Settled = true; r.Reason = "no-window"; return r; }
                r.Caption = caption;
                // the Count below is the count of the user's view: which severities that view shows decides what the wait can see
                try
                {
                    r.FlagsBefore[0] = source.GetFlag(0); r.FlagsBefore[1] = source.GetFlag(1); r.FlagsBefore[2] = source.GetFlag(2);
                    r.FlagsRead = true;
                }
                catch (COMException) { }
                int last = source.Count();
                r.StartCount = last; r.EndCount = last; r.Polls = 1;
                hist.Add(last);
                long lastChange = 0;
                while (true)
                {
                    long now = sw.ElapsedMilliseconds;
                    if (now - lastChange >= o.StableMs) { r.Settled = true; break; }
                    if (now >= o.MaxWaitMs) break;
                    long sleep = Math.Min((long)o.PollMs, (long)o.MaxWaitMs - now);
                    if (sleep > 0) System.Threading.Thread.Sleep((int)sleep);
                    int c = source.Count();
                    r.Polls++;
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
                for (int pass = 0; pass < 2; pass++)
                {
                    res.Errors.Clear(); res.Warnings.Clear(); res.Messages.Clear();
                    res.ErrorsComplete = false; res.WarningsComplete = false; res.MessagesComplete = false;
                    res.Stage = "errors"; s.BeginStage(res.Stage);
                    bool ignored, messagesChanged;
                    res.ErrorCount = ReadWithFlags(s, true, false, false, true, res.Errors, null, -1, o, budget, false, out res.ErrorsTruncated, out ignored);
                    res.ErrorsComplete = !res.ErrorsTruncated;
                    res.Stage = "warnings"; s.BeginStage(res.Stage);
                    res.WarningCount = ReadWithFlags(s, false, true, false, o.FetchWarnings, res.Warnings, res.Errors, res.ErrorCount, o, budget, o.ConfirmErrors, out res.WarningsTruncated, out res.WarningsChanged);
                    res.WarningsComplete = !res.WarningsTruncated && !res.WarningsChanged;
                    res.Stage = "messages"; s.BeginStage(res.Stage);
                    res.MessageCount = ReadWithFlags(s, false, false, true, o.FetchMessages, res.Messages, o.FetchWarnings ? res.Warnings : null, res.WarningCount, o, budget, o.ConfirmErrors, out res.MessagesTruncated, out messagesChanged);
                    res.MessagesComplete = !res.MessagesTruncated && !messagesChanged;
                    int sum = res.ErrorCount + res.WarningCount + res.MessageCount;
                    // false: the sum alone is no proof (rows arrived while the warnings were read, or the list never stood still before)
                    bool sumDecides = !res.WarningsChanged && !messagesChanged && !o.ConfirmAlways;
                    if (sumDecides && sum == res.AllCount) break;
                    res.Stage = "recount"; s.BeginStage(res.Stage);
                    SetFlags(s, true, true, true);
                    int all = AllCountAgain(s, res.AllCount, o, budget);
                    // as many Error rows as the all-on view had before: that can be the all-on list itself (the filter was late), not taken by the sum
                    bool errorsMayBeAll = res.ErrorCount > 0 && res.ErrorCount == res.AllCount;
                    if (sumDecides && !errorsMayBeAll && all > res.AllCount && sum == all) { res.AllCount = all; break; }
                    bool looked = o.ConfirmErrors && !res.ErrorsTruncated && res.AllCount <= sum && sum <= all;
                    if (looked)
                    {
                        res.Stage = "confirm-errors"; s.BeginStage(res.Stage);
                        if (ErrorsAreTheSame(s, res.Errors, res.ErrorCount, o, budget)) { res.ErrorsConfirmed = true; res.AllCount = all; break; }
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
                res.Timing = s.Text();
                res.Ms = s.Clock.Elapsed.TotalMilliseconds;
            }
            return res;
        }
    }
}
