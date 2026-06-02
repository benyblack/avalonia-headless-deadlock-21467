# Minimal repro: `Avalonia.Headless.XUnit` dispatcher deadlock

Repro for **AvaloniaUI/Avalonia#21467** — the headless test host intermittently
deadlocks on low-core CI runners: every test `Passed`, but the host never exits
and CI's `--blame-hang` aborts it after the inactivity window.

- **Package:** `Avalonia.Headless.XUnit` **12.0.4** (latest as of 2026-05-28; nothing newer to bump to)
- **Stack:** `xunit.v3` 3.2.2, `Microsoft.NET.Test.Sdk` 17.14.1, `net8.0`
- **Environment:** frequent on 2-vCPU hosted runners, rare on multi-core dev boxes

## The mechanism

All `[AvaloniaFact]`/`[AvaloniaTheory]` bodies for an assembly run on a **single
shared worker thread** owned by `HeadlessUnitTestSession`. For an async test body
the worker pumps the dispatcher until the test Task completes
(`HeadlessUnitTestSession.DispatchCore`, 12.0.4):

```csharp
var task = action();                       // async test body, on the worker (dispatcher) thread
if (task.Status != TaskStatus.RanToCompletion)
{
    task.ContinueWith((_, s) => ((CancellationTokenSource)s!).Cancel(), cts,
        TaskScheduler.FromCurrentSynchronizationContext());   // post "stop frame" to the dispatcher SC
    ...
    var frame = new DispatcherFrame();
    using var innerCts = cts.Token.Register(() => frame.Continue = false, true);
    Dispatcher.UIThread.PushFrame(frame);  // pump until that posted job runs
    result = task.GetAwaiter().GetResult();
}
```

Meanwhile the xUnit thread is **blocked synchronously** on the `Dispatch` Task
(`...GetResult()` → `SpinThenBlockingWait`).

Any await that resumes **off the dispatcher** (a threadpool or timer thread) makes
a continuation get **posted cross-thread** into the headless dispatcher. Under real
CPU contention that *post → wake* races: `PushFrame` goes to sleep without observing
the just-queued job, so the dispatcher **stops pumping**, the `Dispatch` Task never
completes, and the xUnit thread hangs in `GetResult()` forever. The deadlocked test
varies run-to-run, which is why it reads as a flaky teardown hang rather than a
specific failing test.

This repro just does that, a lot: thousands of tiny async tests whose awaits resume
on the threadpool (`Task.Run`, and a `ConfigureAwait(false)` variant so the test
Task itself completes off-thread), accumulating cross-thread wakes until one is lost.

## How to run

Reproduction needs **genuine CPU contention**, not just a low core *count*. The
scripts pin the whole process tree (shell → `dotnet` → testhost, which inherit
affinity) to 2 logical CPUs and tell the runtime it has 2 CPUs.

```powershell
# Windows
pwsh ./repro-loop.ps1 -Cores 2 -Iterations 200
pwsh ./repro-loop.ps1 -Cores 1            # harsher
```

```bash
# Linux / macOS (uses taskset if present)
CORES=2 ITERATIONS=200 ./repro-loop.sh
```

Scale the pressure without recompiling: `REPRO_CASES` (tests per theory, default
1500 → 3000 total) and `REPRO_AWAITS` (cross-thread wakes per test, default 16).

**Most faithful environment:** an actual 2-vCPU hosted runner — that is where the
original bug (nova2 #81) manifests. `.github/workflows/repro.yml` loops the suite
on `ubuntu-latest` and `windows-latest` and uploads any hang dump as an artifact.

## What a hit looks like

A loop iteration exits non-zero and `--blame-hang` writes a dump under
`TestResults/iter-N/`. In the dump:

- one thread parked in **`Dispatcher.PushFrame`** on the `HeadlessUnitTestSession`
  worker thread, with the test's completion continuation still queued; and
- an **xUnit** thread blocked in `Task...GetResult()` → `SpinThenBlockingWait` on
  that `Dispatch` Task.

That is the #21467 / nova2 #81 signature.

## Notes

- `Task.Run` is used instead of `Task.Delay(1)` only for speed — same
  idle → cross-thread-wake cycle, ~1000× faster (Windows' ~15 ms timer tick makes
  the `Task.Delay` form take minutes per iteration).
- `parallelizeTestCollections` is on (`xunit.runner.json`) to add xUnit threads
  blocked on `Dispatch`, increasing contention. The bug also reproduces with
  `maxParallelThreads: 1` — the deadlock is in the per-test dispatcher pump, not in
  test-level parallelism.
