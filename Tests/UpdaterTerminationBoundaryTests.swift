import AppKit

private func record(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

// Stand-in for the production logger, which UpdateTerminationScheduler.swift references. MainActor-isolated
// so the `await` in SupersededInstanceRetirement's detached task suspends and compiles without a warning.
@MainActor
final class DebugLogger {
    static let shared = DebugLogger()
    func info(_ message: String, source: String) {}
    func warning(_ message: String, source: String) {}
}

@MainActor
private final class TerminationDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if CommandLine.arguments.contains("--original") {
                NSApp.terminate(nil)
            } else {
                UpdateTerminationScheduler.requestTermination()
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        record("termination-requested")
        // Match the real delegate's asynchronous history-save path. Even an immediately
        // ready save cannot execute while terminate occupies the main dispatch queue.
        Task { @MainActor in
            await Task.yield()
            record("history-save-completed")
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        record("termination-completed")
    }
}

@MainActor
private func runFallbackCases() {
    var failed = false
    func expect(_ name: String, _ events: [String], _ expected: [String]) {
        let passed = events == expected
        record((passed ? "fallback-pass " : "fallback-fail ") + name + " " + events.joined(separator: ","))
        if !passed { failed = true }
    }
    func run(begun: Bool, helperLaunches: Bool) -> (events: [String], begun: Bool) {
        var events: [String] = []
        var didBegin = begun
        RestartTerminationFallback.run(
            hasTerminationBegun: { didBegin },
            setTerminationBegun: { didBegin = $0; events.append("begun=\($0)") },
            launchHelper: { events.append("helper"); return helperLaunches },
            cleanup: { events.append("cleanup") },
            exit: { events.append("exit") }
        )
        return (events, didBegin)
    }
    expect("normal-termination-already-begun", run(begun: true, helperLaunches: true).events, [])
    expect("suppressed-terminate", run(begun: false, helperLaunches: true).events, ["begun=true", "helper", "cleanup", "exit"])
    let failedLaunch = run(begun: false, helperLaunches: false)
    expect("helper-launch-failure", failedLaunch.events, ["begun=true", "helper", "begun=false"])
    if failedLaunch.begun { failed = true }
    // Production shape: a MainActor task (a main-queue job) schedules the fallback, whose cleanup
    // starts a MainActor task and pumps the run loop while waiting for it.
    let probe = FallbackProbe()
    Task { @MainActor in
        UpdateTerminationScheduler.performOutsideMainQueueJob {
            RestartTerminationFallback.run(
                hasTerminationBegun: { false },
                setTerminationBegun: { _ in },
                launchHelper: { true },
                cleanup: {
                    Task { @MainActor in probe.taskRan = true }
                    let deadline = Date().addingTimeInterval(2)
                    while !probe.taskRan, Date() < deadline {
                        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
                    }
                },
                exit: { probe.finished = true }
            )
        }
    }
    let giveUp = Date().addingTimeInterval(5)
    while !probe.finished, Date() < giveUp {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    record((probe.finished && probe.taskRan ? "fallback-pass " : "fallback-fail ") + "cleanup-main-actor-task finished=\(probe.finished) taskRan=\(probe.taskRan)")
    if !(probe.finished && probe.taskRan) { failed = true }
    record(failed ? "fallback-failed" : "fallback-completed")
    exit(failed ? 1 : 0)
}

@MainActor
private final class FallbackProbe {
    var taskRan = false
    var finished = false
}

@main
private enum UpdaterTerminationBoundaryTests {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--fallback") {
            runFallbackCases()
            return
        }
        let application = NSApplication.shared
        let delegate = TerminationDelegate()
        application.delegate = delegate
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            record("termination-stuck")
            exit(2)
        }
        withExtendedLifetime(delegate) { application.run() }
    }
}
