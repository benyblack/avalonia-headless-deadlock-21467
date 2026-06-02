using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using Avalonia.Headless.XUnit;

namespace AvHeadlessDeadlockRepro;

/// <summary>
/// Reproduces the headless dispatcher "stops pumping" deadlock
/// (AvaloniaUI/Avalonia#21467) in Avalonia.Headless.XUnit 12.0.4.
///
/// Mechanism (HeadlessUnitTestSession.DispatchCore, 12.0.4):
///   var task = action();                       // async test body, on the single worker (dispatcher) thread
///   task.ContinueWith(_ => cts.Cancel(),        // posts the "stop frame" job to the dispatcher SC
///       TaskScheduler.FromCurrentSynchronizationContext());
///   cts.Token.Register(() => frame.Continue = false, useSyncContext: true);
///   Dispatcher.UIThread.PushFrame(frame);       // pumps until that posted job runs
///   result = task.GetAwaiter().GetResult();     // (xUnit thread is separately blocked on this Dispatch task)
///
/// Every await that resumes off the dispatcher (a threadpool/timer thread) causes a
/// continuation to be *posted cross-thread* into the headless dispatcher. Under heavy
/// CPU contention (2-vCPU hosted runners) that post->wake races: PushFrame goes to
/// sleep without observing the queued job, the dispatcher "stops pumping", the Dispatch
/// task never completes, and the blocked xUnit thread hangs in GetResult() forever.
/// Many short tests accumulate the race until one hits. (Task.Run is used instead of
/// Task.Delay only for speed — same idle->cross-thread-wake cycle, ~1000x faster.)
/// </summary>
public class DeadlockTests
{
    // Tunables via env so the loop script / CI can scale without recompiling.
    private static readonly int CaseCount =
        int.TryParse(Environment.GetEnvironmentVariable("REPRO_CASES"), out var c) ? c : 1500;
    private static readonly int InnerAwaits =
        int.TryParse(Environment.GetEnvironmentVariable("REPRO_AWAITS"), out var a) ? a : 16;

    public static IEnumerable<object[]> Cases()
    {
        var n = CaseCount;
        for (var i = 0; i < n; i++)
            yield return new object[] { i };
    }

    /// <summary>
    /// await Task.Run(...) with the continuation flowing back to the dispatcher SC.
    /// While the pool delegate runs, the dispatcher has no queued jobs so PushFrame
    /// sleeps; the pool thread then posts the continuation — a cross-thread wake of
    /// the sleeping dispatcher frame. The tiny SpinWait widens the "frame is asleep
    /// before the post arrives" window that the lost-wakeup race needs.
    /// </summary>
    [AvaloniaTheory]
    [MemberData(nameof(Cases))]
    public async Task Idle_then_cross_thread_wake(int i)
    {
        _ = i;
        // Thread.Sleep(1) (>= ~1ms) guarantees the off-dispatcher work outlasts the
        // few microseconds PushFrame needs to park, so the dispatcher is reliably
        // ASLEEP when the pool thread posts the continuation cross-thread. That
        // asleep+cross-thread-wake state is what the lost-wakeup race needs; a pure
        // SpinWait posts before the frame parks and almost never exercises it.
        for (var k = 0; k < InnerAwaits; k++)
            await Task.Run(() => Thread.Sleep(1));
    }

    /// <summary>
    /// ConfigureAwait(false) makes the test Task itself *complete* on a threadpool
    /// thread, so DispatchCore's own frame-stop continuation is the one posted
    /// cross-thread. Complements the path above.
    /// </summary>
    [AvaloniaTheory]
    [MemberData(nameof(Cases))]
    public async Task Completes_off_dispatcher(int i)
    {
        _ = i;
        for (var k = 0; k < InnerAwaits; k++)
            await Task.Run(() => Thread.Sleep(1)).ConfigureAwait(false);
    }
}
