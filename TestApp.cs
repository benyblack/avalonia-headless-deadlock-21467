using Avalonia;
using Avalonia.Headless;

// Required wiring for Avalonia.Headless.XUnit: every [AvaloniaFact]/[AvaloniaTheory]
// runs on the assembly's shared HeadlessUnitTestSession worker thread, built from
// this application factory.
[assembly: AvaloniaTestApplication(typeof(AvHeadlessDeadlockRepro.TestAppBuilder))]

namespace AvHeadlessDeadlockRepro;

public static class TestAppBuilder
{
    public static AppBuilder BuildAvaloniaApp() =>
        AppBuilder.Configure<Application>()
            .UseHeadless(new AvaloniaHeadlessPlatformOptions());
}
