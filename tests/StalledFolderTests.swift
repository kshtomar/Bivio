import AppKit

/// Covers Sources/FolderProbe.swift and the code that asks it: with a project folder that stops
/// answering (simulated by a probe question that blocks until released), Bivio stays responsive.
/// The probe gives up in time and holds one thread; autosave keeps the edits and saves once the
/// folder answers; the outside-change check runs off the main thread, one at a time; opening a
/// project waits for its folder; and quitting with unsaved edits asks instead of hanging.
func runStalledFolderTests(_ app:AppController,_ t:TestReport) {
    do {try checkStalledFolders(app,t)} catch {t.fail(error.localizedDescription)}
    app.folderProbe.ask=FolderProbe().ask;app.folderProbe.forget();app.confirmQuitWithoutSaving=nil
    t.finish()
}

/// A stall the test can switch on and release.
private final class Stall {
    private let lock=NSLock(),release=DispatchSemaphore(value:0)
    private var on=false,waiters=0
    private(set) var asked=0
    func start() {lock.lock();on=true;lock.unlock()}
    func end() {lock.lock();on=false;let n=waiters;waiters=0;lock.unlock();for _ in 0..<n {release.signal()}}
    func question(_ path:String) {
        lock.lock();asked += 1
        guard on else{lock.unlock();return}
        waiters += 1;lock.unlock();release.wait()
    }
}

private func checkStalledFolders(_ app:AppController,_ t:TestReport) throws {
    let fm=FileManager.default
    let root=t.folder.appendingPathComponent("Stalled"),main=root.appendingPathComponent("main.tex")
    try? fm.removeItem(at:root);try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let source="\\documentclass{article}\n\\begin{document}\nStall.\n\\end{document}\n"
    try source.write(to:main,atomically:true,encoding:.utf8)
    app.auto.state = .off;app.openProject(main)
    guard waitUntil(60,{!app.isBuilding && app.project != nil}) else {t.fail("The fixture project opens");return}
    let stall=Stall();app.folderProbe.ask={stall.question($0)}

    // 1. The probe gives up within its timeout and doesn't start a second question meanwhile.
    stall.start();app.folderProbe.forget()
    var start=Date()
    let first=app.folderProbe.responds(root)
    let firstTook=Date().timeIntervalSince(start)
    start=Date()
    let second=app.folderProbe.responds(root)
    let secondTook=Date().timeIntervalSince(start)
    t.check(!first && !second && firstTook < Tuning.Files.answerTimeout+0.3 && secondTook < 0.05 && stall.asked == 1,
            "A stalled folder is reported within \(Tuning.Files.answerTimeout) s, and a second question isn't started while the first waits (\(String(format:"%.2f",firstTook)) s, then \(String(format:"%.3f",secondTook)) s; asked \(stall.asked)×)")

    // 2. Autosave while stalled keeps the edits in the editor, then saves once the folder answers.
    //    A real stall also holds the background change check, which reads the folder, so the test
    //    holds its queue too. (Left running, a check that finished during the stall reported the
    //    folder answering again: CI, 2026-12-05.) One check runs during the stall on purpose.
    let filesStalled=DispatchSemaphore(value:0)
    WorkQueues.files.async{filesStalled.wait()}
    app.editor.insertText("Edited while stalled. ",replacementRange:NSRange(location:(app.editor.string as NSString).range(of:"Stall.").location,length:0))
    start=Date()
    _=waitUntil(Tuning.Editing.autosaveDelay+1.2,{false})
    app.pollFiles();_=waitUntil(0.3,{false})
    let responsive=Date().timeIntervalSince(start) < Tuning.Editing.autosaveDelay+2.5
    let disk=(try? String(contentsOf:main,encoding:.utf8)) ?? ""
    t.check(responsive && app.dirty && disk == source && app.status.stringValue.contains("isn't answering"),
            "While the folder is stalled, autosave keeps the edits in the editor, says why, and Bivio stays responsive, a change check included (status: \(app.status.stringValue))")
    filesStalled.signal();stall.end();app.folderProbe.forget()
    let saved=waitUntil(Tuning.Projects.externalChangeCheckInterval+5,{!app.dirty && ((try? String(contentsOf:main,encoding:.utf8)) ?? "").contains("Edited while stalled")})
    t.check(saved,"Once the folder answers again, the edits are saved")

    // 3. The outside-change check runs off the main thread, one at a time.
    let hold=DispatchSemaphore(value:0)
    WorkQueues.files.async{hold.wait()}
    start=Date();app.pollFiles();app.pollFiles()
    let pollTook=Date().timeIntervalSince(start)
    t.check(pollTook < 0.1 && app.pollInFlight,"The change check doesn't wait on the main thread for a busy folder (\(String(format:"%.3f",pollTook)) s)")
    hold.signal()
    try "\\section{New}\n".write(to:root.appendingPathComponent("added.tex"),atomically:true,encoding:.utf8)
    let noticed=waitUntil(10,{
        if app.files.contains(where:{$0.lastPathComponent == "added.tex"}) {return true}
        if !app.pollInFlight {app.pollFiles()}
        return false
    })
    t.check(noticed,"After the folder answers, the change check still notices files added outside Bivio")

    // 4. Opening a project waits for its folder to answer, then opens it.
    let other=t.folder.appendingPathComponent("Other"),otherMain=other.appendingPathComponent("main.tex")
    try? fm.removeItem(at:other);try fm.createDirectory(at:other,withIntermediateDirectories:true)
    try source.write(to:otherMain,atomically:true,encoding:.utf8)
    stall.start();app.folderProbe.forget()
    app.openProjectWhenAnswering(otherMain)
    let waited=Sandbox.real(app.project ?? root) == Sandbox.real(root) && app.status.stringValue.hasPrefix("Waiting for")
    stall.end();app.folderProbe.forget()
    let opened=waitUntil(Tuning.Projects.externalChangeCheckInterval+5,{app.project.map{Sandbox.real($0)} == Sandbox.real(other)})
    t.check(waited && opened,"Opening a project whose folder isn't answering waits (\(waited)), then opens it once it answers (\(opened))")
    _=waitUntil(60,{!app.isBuilding})

    // 5. Quitting with unsaved edits and a stalled folder asks, rather than hanging on the save.
    app.editor.insertText("x",replacementRange:NSRange(location:0,length:0))
    stall.start();app.folderProbe.forget()
    var asked=false
    app.confirmQuitWithoutSaving={asked=true;return false}
    start=Date()
    let stay=app.applicationShouldTerminate(NSApp)
    let quitTook=Date().timeIntervalSince(start)
    app.confirmQuitWithoutSaving={true}
    let leave=app.applicationShouldTerminate(NSApp)
    stall.end();app.folderProbe.forget();app.confirmQuitWithoutSaving=nil
    t.check(asked && stay == .terminateCancel && leave == .terminateNow && quitTook < 2,"Quitting with unsaved edits while the folder is stalled asks first and doesn't hang (\(String(format:"%.2f",quitTook)) s)")
    _=waitUntil(5,{!app.dirty})
}
