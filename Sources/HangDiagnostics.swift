import Foundation
import Darwin
import os

/// Bivio's hang watchdog. It runs on a thread of its own ("Bivio.diagnostics"), not a dispatch worker
/// thread, so it keeps working when every worker thread is stuck — which is how the hang of
/// 2026-12-04 began. It writes a report to its folder (~/Library/Logs/Bivio) when:
/// - the main thread doesn't answer for Tuning.Diagnostics.mainStallSeconds (Bivio looks frozen), or
/// - Bivio's thread count reaches Tuning.Diagnostics.threadWarningCount (threads piling up).
/// A report lists every thread with its state, processor time and name, then the call stacks macOS's
/// `sample` tool records for every thread, each with the queue it serves (Bivio's own queues are
/// named "Bivio.…"; see WorkQueues). Reports stay on this Mac; nothing is sent anywhere.
final class HangDiagnostics {
    let folder: URL
    let mainStallSeconds: TimeInterval
    let threadWarningCount: Int
    private let lock = NSLock()
    private var lastAnswer = Date(), pingPending = false, stallReported = false
    private var lastThreadReport = Date.distantPast
    private var thread: Thread?
    private let logger = Logger(subsystem: "Bivio", category: "diagnostics")

    init(folder: URL, mainStallSeconds: TimeInterval = Tuning.Diagnostics.mainStallSeconds,
         threadWarningCount: Int = Tuning.Diagnostics.threadWarningCount) {
        self.folder = folder; self.mainStallSeconds = mainStallSeconds; self.threadWarningCount = threadWarningCount
    }

    func start() {
        guard thread == nil else { return }
        lock.lock(); lastAnswer = Date(); lock.unlock()
        let watcher = Thread { [weak self] in self?.watch() }
        watcher.name = "Bivio.diagnostics"; watcher.qualityOfService = .utility
        thread = watcher; watcher.start()
    }
    func stop() { thread?.cancel(); thread = nil }

    private func watch() {
        while !Thread.current.isCancelled {
            Thread.sleep(forTimeInterval: Tuning.Diagnostics.checkInterval)
            if Thread.current.isCancelled { return }
            askMainThread()
            let now = Date()
            lock.lock()
            let silent = now.timeIntervalSince(lastAnswer)
            let newStall = silent >= mainStallSeconds && !stallReported
            if silent >= mainStallSeconds { stallReported = true } else { stallReported = false }
            lock.unlock()
            if newStall { capture(reason: "The main thread hasn't answered for \(Int(silent)) seconds") }
            let threads = HangDiagnostics.threadCount()
            if threads >= threadWarningCount, now.timeIntervalSince(lastThreadReport) >= Tuning.Diagnostics.threadReportCooldown {
                lastThreadReport = now
                capture(reason: "Bivio has \(threads) threads (a report is written at \(threadWarningCount))")
            }
        }
    }

    /// Asks the main thread to answer through its run loop rather than a dispatch queue, so the
    /// question gets through even when no worker thread is free.
    private func askMainThread() {
        lock.lock(); let waiting = pingPending; pingPending = true; lock.unlock()
        guard !waiting else { return }
        let main = CFRunLoopGetMain()
        CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.lastAnswer = Date(); self.pingPending = false; self.lock.unlock()
        }
        CFRunLoopWakeUp(main)
    }

    // MARK: Reports

    /// Writes a report now and returns where. Takes a few seconds (`sample` records call stacks), so
    /// it runs on the watchdog's thread, or a thread of the caller's own: never the main thread.
    @discardableResult func capture(reason: String) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        var url = folder.appendingPathComponent("Bivio-\(formatter.string(from: Date())).txt"), n = 2
        while fm.fileExists(atPath: url.path) { url = folder.appendingPathComponent("Bivio-\(formatter.string(from: Date()))-\(n).txt"); n += 1 }
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        var text = """
        Bivio diagnostic report
        Reason:  \(reason)
        Time:    \(ISO8601DateFormatter().string(from: Date()))
        Version: \(version)
        Process: \(getpid())
        Threads: \(HangDiagnostics.threadCount())

        Bivio's own background work runs on queues named "Bivio.…" (build, syncTeX, agentBridge,
        packages, symbols, previews). Other queues and unnamed threads belong to macOS frameworks.

        \(HangDiagnostics.threadTable())
        """
        try? text.write(to: url, atomically: true, encoding: .utf8)
        let stacks = folder.appendingPathComponent(".sample-\(UUID().uuidString).txt")
        if let problem = HangDiagnostics.sample(into: stacks) {
            text += "\n── Call stacks ──\n\nNot recorded: \(problem)\n"
        } else {
            text += "\n── Call stacks (sample, \(Tuning.Diagnostics.sampleSeconds) s) ──\n\n" + ((try? String(contentsOf: stacks, encoding: .utf8)) ?? "")
        }
        try? fm.removeItem(at: stacks)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        prune()
        logger.error("\(reason, privacy: .public); report written to \(url.lastPathComponent, privacy: .public)")
        return url
    }

    /// Keeps the newest Tuning.Diagnostics.keptReports reports.
    private func prune() {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("Bivio-") && $0.hasSuffix(".txt") }.sorted(by: >)
        for name in names.dropFirst(Tuning.Diagnostics.keptReports) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    /// Runs macOS's `sample` on this process. Returns why it couldn't, or nil.
    static func sample(into file: URL) -> String? {
        let tool = "/usr/bin/sample"
        guard FileManager.default.isExecutableFile(atPath: tool) else { return "\(tool) isn't on this Mac." }
        let args = [tool, String(getpid()), String(Tuning.Diagnostics.sampleSeconds), "-file", file.path]
        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions); defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var argv = args.map { strdup($0) } + [nil]; defer { argv.forEach { free($0) } }
        var child: pid_t = 0
        guard posix_spawn(&child, tool, &actions, nil, &argv, nil) == 0 else { return "sample couldn't be started." }
        let deadline = Date().addingTimeInterval(Tuning.Diagnostics.sampleTimeout)
        var status: Int32 = 0
        while waitpid(child, &status, WNOHANG) == 0 {
            if Date() > deadline { kill(child, SIGKILL); waitpid(child, &status, 0); return "sample took longer than \(Int(Tuning.Diagnostics.sampleTimeout)) seconds." }
            usleep(100_000)
        }
        guard FileManager.default.fileExists(atPath: file.path) else {
            return "sample couldn't read this process (a build with the hardened runtime allows it only for debugging)."
        }
        return nil
    }

    // MARK: Threads

    static func threadCount() -> Int {
        var list: thread_act_array_t?; var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return -1 }
        for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: list), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        return Int(count)
    }

    /// One line per thread: id, state, processor time and name (for threads that have one).
    static func threadTable() -> String {
        var list: thread_act_array_t?; var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return "Threads: unavailable\n" }
        defer {
            for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: list), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        }
        var lines: [String] = [], states: [String: Int] = [:]
        for i in 0..<Int(count) {
            let port = list[i]
            var basic = thread_basic_info(); var basicCount = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
            let ok = withUnsafeMutablePointer(to: &basic) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &basicCount) } } == KERN_SUCCESS
            var ident = thread_identifier_info(); var identCount = mach_msg_type_number_t(MemoryLayout<thread_identifier_info>.size / MemoryLayout<natural_t>.size)
            let hasID = withUnsafeMutablePointer(to: &ident) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(identCount)) { thread_info(port, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &identCount) } } == KERN_SUCCESS
            var name = ""
            if let pthread = pthread_from_mach_thread_np(port) {
                var buffer = [CChar](repeating: 0, count: 128)
                if pthread_getname_np(pthread, &buffer, buffer.count) == 0 { name = String(cString: buffer) }
            }
            let state: String
            if !ok { state = "unknown" } else if basic.flags & TH_FLAGS_IDLE != 0 { state = "idle" } else {
                switch basic.run_state {
                case TH_STATE_RUNNING: state = "running"
                case TH_STATE_WAITING: state = "waiting"
                case TH_STATE_STOPPED: state = "stopped"
                case TH_STATE_UNINTERRUPTIBLE: state = "uninterruptible"
                case TH_STATE_HALTED: state = "halted"
                default: state = "state \(basic.run_state)"
                }
            }
            states[state, default: 0] += 1
            let cpu = Double(basic.user_time.seconds + basic.system_time.seconds) + Double(basic.user_time.microseconds + basic.system_time.microseconds) / 1_000_000
            lines.append(String(format: "  %-12@ %-15@ cpu %7.2fs  %@", hasID ? String(format: "0x%llx", ident.thread_id) as NSString : "?" as NSString, state as NSString, cpu, (name.isEmpty ? "-" : name) as NSString))
        }
        let summary = states.sorted { $0.value > $1.value }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        return "── Threads (\(count): \(summary)) ──\n\n" + lines.joined(separator: "\n") + "\n"
    }
}
