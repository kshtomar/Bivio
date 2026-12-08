import AppKit

/// Covers Sources/FolderProbe.swift and the code that asks it: with a project folder that stops
/// answering (simulated by a probe question that blocks until released), Bivio stays responsive.
/// The probe gives up in time and holds one thread; autosave keeps the edits and saves once the
/// folder answers; the outside-change check runs off the main thread, one at a time; opening a
/// project waits for its folder; and quitting with unsaved edits asks instead of hanging.
///
/// Free of timing races, so a slow or busy machine (CI) gets the same result as a fast one:
/// - Each stall starts from a quiet state: no probe question and no change check still running,
///   so nothing left over from earlier can answer for the folder during the stall.
/// - A stall holds the change check too (its queue), as a real stall does: it reads the folder.
/// - The test waits for what it expects to happen (autosave reporting, a project opening), never
///   for a fixed time. Time limits are far below "forever": a simulated stall never ends by
///   itself, so any limit proves Bivio didn't wait on the folder.
func runStalledFolderTests(_ app:AppController,_ t:TestReport) {
    do {try checkStalledFolders(app,t)} catch {t.fail(error.localizedDescription)}
    app.folderProbe.ask=FolderProbe().ask;app.folderProbe.forget();app.confirmQuitWithoutSaving=nil
    t.finish()
}

/// A stall the test can switch on and release.
private final class Stall {
    private let lock=NSLock(),release=DispatchSemaphore(value:0)
    private var on=false,waiters=0,count=0
    var asked:Int {lock.lock();defer{lock.unlock()};return count}
    func start() {lock.lock();on=true;lock.unlock()}
    func end() {lock.lock();on=false;let n=waiters;waiters=0;lock.unlock();for _ in 0..<n {release.signal()}}
    func question(_ path:String) {
        lock.lock();count += 1
        guard on else{lock.unlock();return}
        waiters += 1;lock.unlock();release.wait()
    }
}

/// Generous limits for things that happen at once, or after a known delay. A stalled call never
/// returns by itself, so these only rule out waiting on the folder, not a slow machine.
private let prompt:TimeInterval=1
private let patience:TimeInterval=20

private func checkStalledFolders(_ app:AppController,_ t:TestReport) throws {
    let fm=FileManager.default
    let root=t.folder.appendingPathComponent("Stalled"),main=root.appendingPathComponent("main.tex")
    try? fm.removeItem(at:root);try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let source="\\documentclass{article}\n\\begin{document}\nStall.\n\\end{document}\n"
    try source.write(to:main,atomically:true,encoding:.utf8)
    app.auto.state = .off;app.openProject(main)
    guard waitUntil(60,{!app.isBuilding && app.project != nil}) else {t.fail("The fixture project opens");return}
    let stall=Stall();app.folderProbe.ask={stall.question($0)}

    /// No question about `folder` is still out: one is asked (the stall is off) and answered.
    func probeSettled(_ folder:URL)->Bool {app.folderProbe.forget();return waitUntil(patience,{app.folderProbe.responds(folder)})}
    /// No change check is running or queued; its result, posted to the main run loop, has landed.
    func changeCheckSettled()->Bool {waitUntil(patience,{WorkQueues.files.sync{};return !app.pollInFlight})}

    // 1. The probe gives up within its timeout and doesn't start a second question meanwhile.
    try require(probeSettled(root),"The fixture folder answers before the stall")
    let askedBefore=stall.asked
    stall.start();app.folderProbe.forget()
    var start=Date()
    let first=app.folderProbe.responds(root)
    let firstTook=Date().timeIntervalSince(start)
    start=Date()
    let second=app.folderProbe.responds(root)
    let secondTook=Date().timeIntervalSince(start)
    let askedDuring=stall.asked-askedBefore
    t.check(!first && !second && firstTook >= Tuning.Files.answerTimeout*0.9 && firstTook < Tuning.Files.answerTimeout+prompt
            && secondTook < Tuning.Files.answerTimeout/2 && askedDuring == 1,
            "A stalled folder is reported after the \(Tuning.Files.answerTimeout) s wait, and a second question isn't started while the first waits (\(String(format:"%.2f",firstTook)) s, then \(String(format:"%.3f",secondTook)) s; asked \(askedDuring)×)")

    // 2. Autosave while stalled keeps the edits in the editor, then saves once the folder answers.
    //    The change check is stalled too, and one runs during the stall: it must not report the
    //    folder answering. (Left running, one that finished during the stall did: CI, 2026-12-05.)
    //    The test starts that check itself, after autosave has reported the stall, with the timer
    //    that normally starts it paused, so it is always a new check that runs then.
    try require(changeCheckSettled(),"No change check is left running before the stall")
    let checkTimer=app.pollTimer?.fireDate
    app.pollTimer?.fireDate = .distantFuture
    let filesStalled=DispatchSemaphore(value:0)
    WorkQueues.files.async{filesStalled.wait()}
    app.editor.insertText("Edited while stalled. ",replacementRange:NSRange(location:(app.editor.string as NSString).range(of:"Stall.").location,length:0))
    start=Date()
    let reported=waitUntil(patience,{app.status.stringValue.hasPrefix("Not saved yet")})
    let reportTook=Date().timeIntervalSince(start)
    let idle = !app.pollInFlight
    app.pollFiles()
    let checking=idle && app.pollInFlight
    _=waitUntil(prompt,{!app.status.stringValue.contains("isn't answering")})   // a wrong report would land now
    let disk=(try? String(contentsOf:main,encoding:.utf8)) ?? ""
    t.check(reported && reportTook < Tuning.Editing.autosaveDelay+Tuning.Files.answerTimeout+prompt && checking && app.dirty && disk == source
            && app.status.stringValue.hasPrefix("Not saved yet") && app.status.stringValue.contains("isn't answering"),
            "While the folder is stalled, autosave keeps the edits in the editor and says why within \(String(format:"%.2f",reportTook)) s, and a change check started meanwhile (\(checking)) doesn't report it answering (status: \(app.status.stringValue))")
    filesStalled.signal();stall.end();app.folderProbe.forget()
    if let checkTimer {app.pollTimer?.fireDate=max(checkTimer,Date())}
    let saved=waitUntil(patience,{!app.dirty && !app.folderStalled && ((try? String(contentsOf:main,encoding:.utf8)) ?? "").contains("Edited while stalled")})
    t.check(saved,"Once the folder answers again, the edits are saved and the stall message clears")

    // 3. The outside-change check runs off the main thread, one at a time.
    try require(changeCheckSettled(),"No change check is left running before the busy folder")
    let hold=DispatchSemaphore(value:0)
    WorkQueues.files.async{hold.wait()}
    start=Date();app.pollFiles()
    let started=app.pollInFlight
    app.pollFiles()
    let pollTook=Date().timeIntervalSince(start)
    _=waitUntil(prompt,{!app.pollInFlight})   // a check reading the folder anywhere but its queue would finish now
    t.check(started && app.pollInFlight && pollTook < prompt,"The change check reads the folder on its own queue and doesn't wait on the main thread for a busy folder (\(String(format:"%.3f",pollTook)) s; still waiting for the folder: \(app.pollInFlight))")
    hold.signal()
    try "\\section{New}\n".write(to:root.appendingPathComponent("added.tex"),atomically:true,encoding:.utf8)
    let noticed=waitUntil(patience,{
        if app.files.contains(where:{$0.lastPathComponent == "added.tex"}) {return true}
        if !app.pollInFlight {app.pollFiles()}
        return false
    })
    t.check(noticed,"After the folder answers, the change check still notices files added outside Bivio")

    // A completed background read may still be waiting for the main run loop when a local
    // edit is saved. Deliver that old result after saving, without relying on a timing race.
    try require(changeCheckSettled(),"No change check is left before the stale-read case")
    let pollDate=app.pollTimer?.fireDate
    app.pollTimer?.fireDate = .distantFuture
    app.pollFiles();WorkQueues.files.sync{}
    try require(app.pollInFlight,"The background result is queued for the main run loop")
    let updated=app.editor.string + "% Saved after the background disk read.\n"
    app.editor.insertText(updated,replacementRange:NSRange(location:0,length:(app.editor.string as NSString).length))
    try require(app.saveCurrent(interactive:false),"The newer edit saves before the old result arrives")
    try require(waitUntil(patience,{!app.pollInFlight}),"The queued disk-read result arrives")
    t.check(app.editor.string == updated && app.loadedText == updated && !app.dirty
            && (try? String(contentsOf:main,encoding:.utf8)) == updated,
            "An old background disk read cannot replace a newer saved edit")
    if let pollDate {app.pollTimer?.fireDate=max(pollDate,Date())}

    // 4. Opening a project waits for its folder to answer, then opens it.
    let other=t.folder.appendingPathComponent("Other"),otherMain=other.appendingPathComponent("main.tex")
    try? fm.removeItem(at:other);try fm.createDirectory(at:other,withIntermediateDirectories:true)
    try source.write(to:otherMain,atomically:true,encoding:.utf8)
    try require(probeSettled(other),"The second folder answers before the stall")
    stall.start();app.folderProbe.forget()
    app.openProjectWhenAnswering(otherMain)
    let waited=Sandbox.real(app.project ?? root) == Sandbox.real(root) && app.status.stringValue.hasPrefix("Waiting for")
    stall.end();app.folderProbe.forget()
    let opened=waitUntil(patience,{app.project.map{Sandbox.real($0)} == Sandbox.real(other)})
    t.check(waited && opened,"Opening a project whose folder isn't answering waits (\(waited)), then opens it once it answers (\(opened))")
    _=waitUntil(60,{!app.isBuilding})

    // 5. Quitting with unsaved edits and a stalled folder asks, rather than hanging on the save.
    try require(probeSettled(other),"The open folder answers before the stall")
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
    t.check(asked && stay == .terminateCancel && leave == .terminateNow && quitTook < Tuning.Files.answerTimeout+prompt,
            "Quitting with unsaved edits while the folder is stalled asks first and doesn't hang (\(String(format:"%.2f",quitTook)) s)")
    _=waitUntil(patience,{!app.dirty})
}
