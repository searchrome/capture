import AppKit

let workerArguments = Array(CommandLine.arguments.dropFirst())
if workerArguments == [LocalTextWorker.argument] ||
    workerArguments == [LocalTextWorker.argument, LocalTextWorker.fastArgument] {
    Task {
        do {
            try await LocalTextWorker.run(preferSpeed: workerArguments.count == 2)
            exit(EXIT_SUCCESS)
        } catch {
            exit(EXIT_FAILURE)
        }
    }
    dispatchMain()
}

// The executable entry point runs on the main thread.
MainActor.assumeIsolated {
    let application = NSApplication.shared
    let appDelegate = AppDelegate()
    application.delegate = appDelegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(appDelegate) {
        application.run()
    }
}
