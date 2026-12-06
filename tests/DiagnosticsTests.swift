import AppKit
import Darwin

/// Covers Sources/HangDiagnostics.swift, Sources/WorkQueues.swift and the agent bridge's limits:
/// Bivio's queues have neutral "Bivio." names; the watchdog writes a report when threads pile up
/// and when the main thread stops answering, with a thread table and call stacks; old reports are
/// pruned; and idle agent connections can neither hold threads nor lock out a real request.
func runDiagnosticsTests(_ app:AppController,_ t:TestReport) {
    do {try checkDiagnostics(app,t)} catch {t.fail(error.localizedDescription)}
    t.finish()
}

private func reports(in folder:URL)->[URL] {
    ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? [])
        .filter{$0.lastPathComponent.hasPrefix("Bivio-") && $0.pathExtension == "txt"}.sorted{$0.lastPathComponent < $1.lastPathComponent}
}

private func checkDiagnostics(_ app:AppController,_ t:TestReport) throws {
    let fm=FileManager.default
    // 1. Neutral, distinct queue names.
    let labels=WorkQueues.all.map(\.label)
    t.check(labels.allSatisfy{$0.hasPrefix("Bivio.") && !$0.lowercased().contains("github")} && Set(labels).count == labels.count,"Bivio's work queues have neutral, distinct names: \(labels)")

    // 2. Too many threads: a report with the thread table and call stacks.
    let threadsFolder=t.folder.appendingPathComponent("diagnostics-threads")
    try? fm.removeItem(at:threadsFolder)
    let busy=HangDiagnostics(folder:threadsFolder,mainStallSeconds:3600,threadWarningCount:1)
    busy.start()
    let wrote=waitUntil(30,{reports(in:threadsFolder).contains{((try? String(contentsOf:$0,encoding:.utf8)) ?? "").contains("── Call stacks")}})
    busy.stop()
    let threadReport=reports(in:threadsFolder).first.flatMap{try? String(contentsOf:$0,encoding:.utf8)} ?? ""
    t.check(wrote && threadReport.contains("Reason:  Bivio has") && threadReport.contains("── Threads (") && threadReport.contains("Bivio.diagnostics"),
            "A thread-count report is written, listing every thread (the watchdog's own is named Bivio.diagnostics)")
    if threadReport.contains("Not recorded:") {t.note("sample couldn't record call stacks here: \(threadReport.components(separatedBy:"Not recorded: ").last?.prefix(120) ?? "")")}
    else {
        // sample can label a main thread serving several nested queues as DispatchQueue_<multiple>.
        // Require a real thread record/call graph, rather than one specific OS queue-name spelling.
        let mainRecord = threadReport.contains("com.apple.main-thread") || threadReport.range(of: #"Thread_[0-9]+: Main Thread\s+DispatchQueue_"#, options: .regularExpression) != nil
        t.check(mainRecord && threadReport.contains("Call graph:"), "The report includes sample's main-thread call stacks with queue information")
    }
    t.check(labels.allSatisfy { threadReport.contains($0) }, "The diagnostic report describes every registered Bivio work queue")

    // 3. The main thread stops answering: a report, written while it is still blocked.
    let stallFolder=t.folder.appendingPathComponent("diagnostics-stall")
    try? fm.removeItem(at:stallFolder)
    let watchdog=HangDiagnostics(folder:stallFolder,mainStallSeconds:1.5,threadWarningCount:100_000)
    watchdog.start()
    _=waitUntil(2.5,{false})
    let quiet=reports(in:stallFolder).isEmpty
    Thread.sleep(forTimeInterval:3.5)   // the main thread is blocked here
    let stalled=waitUntil(30,{reports(in:stallFolder).contains{((try? String(contentsOf:$0,encoding:.utf8)) ?? "").contains("hasn't answered")}})
    watchdog.stop()
    t.check(quiet && stalled,"A blocked main thread produces a report (none while it answered: \(quiet))")

    // 4. Only the newest reports are kept.
    let pruneFolder=t.folder.appendingPathComponent("diagnostics-prune")
    try? fm.removeItem(at:pruneFolder);try fm.createDirectory(at:pruneFolder,withIntermediateDirectories:true)
    for i in 0..<(Tuning.Diagnostics.keptReports+5) {try "old".write(to:pruneFolder.appendingPathComponent(String(format:"Bivio-2000-01-01-0000%02d.txt",i)),atomically:true,encoding:.utf8)}
    let newest=HangDiagnostics(folder:pruneFolder).capture(reason:"Test")
    let kept=reports(in:pruneFolder)
    t.check(kept.count == Tuning.Diagnostics.keptReports && newest.map{kept.contains($0)} == true,"Old reports are pruned to the newest \(Tuning.Diagnostics.keptReports) (kept \(kept.count))")

    // 5. Agent connections: idle ones hold no threads and can't lock out a real request.
    let socketFolder=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("bv-\(getpid())")
    try? fm.removeItem(at:socketFolder)
    let socketPath=socketFolder.appendingPathComponent("b.sock").path
    let bridge=try BivioAgentBridge(app:app,path:socketPath)
    defer {try? fm.removeItem(at:socketFolder)}
    func connect()->Int32 {
        let fd=socket(AF_UNIX,SOCK_STREAM,0)
        var address=sockaddr_un();address.sun_family=sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of:&address.sun_path){$0.copyBytes(from:Array(socketPath.utf8)+[0])}
        let ok=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))}}
        if ok != 0 {close(fd);return -1}
        return fd
    }
    _=waitUntil(1,{false})
    let before=HangDiagnostics.threadCount()
    let idle=(0..<40).map{_ in connect()}
    _=waitUntil(1,{false})
    let during=HangDiagnostics.threadCount()
    let open=bridge.openConnections
    // A real request on a new connection is still answered.
    let client=connect()
    let request="{\"id\":\"t1\",\"method\":\"get_state\",\"params\":{},\"expires_at\":\(Date().timeIntervalSince1970+60)}\n"
    _=request.withCString{write(client,$0,strlen($0))}
    var reply=Data(),buffer=[UInt8](repeating:0,count:65536)
    var flags=fcntl(client,F_GETFL);flags|=O_NONBLOCK;_=fcntl(client,F_SETFL,flags)
    let answered=waitUntil(10,{
        let n=read(client,&buffer,buffer.count)
        if n>0 {reply.append(contentsOf:buffer.prefix(n))}
        return reply.contains(10)
    })
    close(client);idle.forEach{if $0>=0 {close($0)}}
    // macOS itself turns some connections away while its accept queue is full; that is expected.
    let connected=idle.filter{$0>=0}.count
    t.check(connected >= Tuning.Agents.maxOpenConnections && open <= Tuning.Agents.maxOpenConnections,"Open agent connections stay within \(Tuning.Agents.maxOpenConnections) (\(open) open; \(connected) of 40 idle clients connected)")
    t.check(answered && String(decoding:reply,as:UTF8.self).contains("\"session_id\""),"A real agent request is answered while 40 idle connections wait")
    t.check(during-before < 5,"Idle agent connections hold no threads (\(before) before, \(during) with 40 idle)")
    _=waitUntil(1,{false})
    t.check(bridge.openConnections == 0,"Closed agent connections are forgotten (\(bridge.openConnections) left)")
}
