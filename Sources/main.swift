import AppKit

// Tests: --list-tests prints the suites and the files each covers; --test <suite> <folder> runs
// one (see tests/TestRegistry.swift and scripts/test-changed.sh).
let startTest = testRequestedOnCommandLine()

let application = NSApplication.shared
let controller = AppController()
application.setActivationPolicy(.regular)
application.delegate = controller
if let startTest {
    NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
        startTest(controller)
    }
}
application.run()
