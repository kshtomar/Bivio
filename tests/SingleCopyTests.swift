import AppKit

/// Covers Sources/SingleCopy.swift and its hooks in App.swift: which launches are ordinary, the
/// running lock (one holder; freed when the holder quits or crashes; never inherited by helpers),
/// which installed copy a build hands over to, the decision that combines them, and that a launch
/// handing over collects the files to open, opens nothing itself and quits without asking.
/// Every lock here is in the test folder; the real one in Application Support is never touched.
func runSingleCopyTests(_ app:AppController,_ t:TestReport) {
    do {try checkSingleCopy(app,t)} catch {t.fail(error.localizedDescription)}
    SingleCopy.release();app.handOverTo=nil;app.handOverFiles=[]
    t.finish()
}

private func checkSingleCopy(_ app:AppController,_ t:TestReport) throws {
    let fm=FileManager.default,me=getpid()

    // Ordinary launches
    t.check(SingleCopy.isOrdinaryLaunch(["/x/Bivio"]) && SingleCopy.isOrdinaryLaunch(["/x/Bivio","-NSDocumentRevisionsDebugMode","YES"])
            && SingleCopy.isOrdinaryLaunch(["/x/Bivio","--this-copy"]),
            "Opening Bivio, with macOS's own arguments or --this-copy, is an ordinary launch")
    t.check(!SingleCopy.isOrdinaryLaunch(["/x/Bivio","--test","files","/tmp/r"]) && !SingleCopy.isOrdinaryLaunch(["/x/Bivio","--project","/p"])
            && !SingleCopy.isOrdinaryLaunch(["/x/Bivio","--agent-socket","/s"]),
            "Test runs and launches with --project or --agent-socket are deliberate and left alone")

    // The running lock
    let locks=t.folder.appendingPathComponent("Locks")
    try require(SingleCopy.claim(in:locks) == .claimed,"A free lock was not claimed")
    let written=try String(contentsOf:locks.appendingPathComponent("Running.lock"),encoding:.utf8)
    t.check(written == "\(me)\n","The holder writes its process ID into the lock")
    t.check(SingleCopy.claim(in:locks) == .heldBy(me),"A second claim learns which Bivio holds the lock")
    SingleCopy.release()
    t.check(SingleCopy.claim(in:locks) == .claimed,"Released, the lock can be claimed again")

    // Helpers started while holding it don't keep it: posix_spawn without close-on-exec-by-default,
    // the way a stray helper would inherit it.
    var helper:pid_t=0
    let spawned=["/bin/sleep","30"].withCStrings{posix_spawn(&helper,"/bin/sleep",nil,nil,$0,environ)}
    try require(spawned == 0,"Couldn't start a helper")
    SingleCopy.release()
    let freed=SingleCopy.claim(in:locks)
    kill(helper,SIGKILL);waitpid(helper,nil,0)
    t.check(freed == .claimed,"A helper process started by Bivio never holds the lock after Bivio lets go")
    SingleCopy.release()

    // Another process holds it; it crashes.
    let holder=Process(),ready=t.folder.appendingPathComponent("perl-ready")
    holder.executableURL=URL(fileURLWithPath:"/usr/bin/perl")
    holder.arguments=["-e",#"use Fcntl ":flock"; open(F,"+<",$ARGV[0]) or die; flock(F,LOCK_EX) or die; truncate(F,0); seek(F,0,0); syswrite(F,"$$\n"); open(R,">",$ARGV[1]); close(R); sleep 60"#,
                      locks.appendingPathComponent("Running.lock").path,ready.path]
    try holder.run()
    try require(waitUntil(10){fm.fileExists(atPath:ready.path)},"The other holder didn't start")
    t.check(SingleCopy.claim(in:locks) == .heldBy(holder.processIdentifier),"A lock held by another process names that process")
    kill(holder.processIdentifier,SIGKILL);holder.waitUntilExit()
    t.check(SingleCopy.claim(in:locks) == .claimed,"When the holder crashes, macOS frees the lock and the next launch claims it")
    SingleCopy.release()

    // A holder that never writes its ID: the launch gives up quickly and starts.
    let silent=Process(),silentReady=t.folder.appendingPathComponent("perl-silent")
    silent.executableURL=URL(fileURLWithPath:"/usr/bin/perl")
    silent.arguments=["-e",#"use Fcntl ":flock"; open(F,"+<",$ARGV[0]) or die; flock(F,LOCK_EX) or die; truncate(F,0); open(R,">",$ARGV[1]); close(R); sleep 60"#,
                      locks.appendingPathComponent("Running.lock").path,silentReady.path]
    try silent.run()
    try require(waitUntil(10){fm.fileExists(atPath:silentReady.path)},"The silent holder didn't start")
    let started=Date(),unknown=SingleCopy.claim(in:locks,wait:0.2)
    kill(silent.processIdentifier,SIGKILL);silent.waitUntilExit()
    t.check(unknown == .unavailable && Date().timeIntervalSince(started) < 2,"A lock whose holder never says who it is costs at most the wait")

    // The installed copy
    let home=URL(fileURLWithPath:"/Users/someone")
    let build=URL(fileURLWithPath:"/Users/someone/Projects/Bivio/build/Bivio.app")
    let homeApp=URL(fileURLWithPath:"/Users/someone/Applications/Bivio.app"),systemApp=URL(fileURLWithPath:"/Applications/Bivio.app")
    t.check(SingleCopy.isInstalled(homeApp,home:home) && SingleCopy.isInstalled(systemApp,home:home)
            && !SingleCopy.isInstalled(build,home:home) && !SingleCopy.isInstalled(URL(fileURLWithPath:"/Applications Old/Bivio.app"),home:home),
            "Installed means in /Applications or ~/Applications; build folders are not")
    t.check(SingleCopy.installedCopy(for:build,build:16,among:[(build,16),(homeApp,16)],home:home) == homeApp,
            "A build hands over to an installed copy of the same build")
    t.check(SingleCopy.installedCopy(for:build,build:16,among:[(homeApp,17),(systemApp,16)],home:home) == homeApp,
            "Of several installed copies, the newest takes over")
    t.check(SingleCopy.installedCopy(for:build,build:17,among:[(homeApp,16)],home:home) == nil,
            "A build newer than the installed copy (a change being tried out) starts as asked")
    t.check(SingleCopy.installedCopy(for:homeApp,build:16,among:[(systemApp,18)],home:home) == nil
            && SingleCopy.installedCopy(for:build,build:16,among:[],home:home) == nil,
            "An installed copy runs itself, and a build runs when nothing is installed")

    // The decision
    let decisions=t.folder.appendingPathComponent("Decisions")
    let fakeBuild=t.folder.appendingPathComponent("build/Bivio.app")
    try fm.createDirectory(at:fakeBuild.appendingPathComponent("Contents"),withIntermediateDirectories:true)
    try (["CFBundleIdentifier":"local.bivio.editor","CFBundleVersion":"16"] as NSDictionary).write(to:fakeBuild.appendingPathComponent("Contents/Info.plist"))
    let installed:()->[(url:URL,build:Int)]={[(systemApp,16)]}
    t.check(SingleCopy.handOverTarget(arguments:["Bivio","--project","/p"],lockFolder:decisions,me:fakeBuild,copies:installed) == nil
            && SingleCopy.claim(in:decisions) == .claimed,
            "A deliberate launch starts as asked and leaves the lock alone")
    t.check(SingleCopy.handOverTarget(arguments:["Bivio"],lockFolder:decisions,me:fakeBuild,copies:installed) == Bundle.main.bundleURL,
            "With Bivio already running, an ordinary launch goes to that one")
    SingleCopy.release()
    t.check(SingleCopy.handOverTarget(arguments:["Bivio"],lockFolder:decisions,me:fakeBuild,copies:installed) == systemApp
            && SingleCopy.claim(in:decisions) == .claimed,
            "A build with nothing running opens the installed copy, and lets go of the lock for it")
    SingleCopy.release()
    t.check(SingleCopy.handOverTarget(arguments:["Bivio","--this-copy"],lockFolder:decisions,me:fakeBuild,copies:installed) == nil
            && SingleCopy.claim(in:decisions) == .heldBy(me),
            "--this-copy runs the build and holds the lock")
    SingleCopy.release()
    t.check(SingleCopy.handOverTarget(arguments:["Bivio"],lockFolder:decisions,me:fakeBuild,copies:{[]}) == nil
            && SingleCopy.claim(in:decisions) == .heldBy(me),
            "With nothing running or installed, the launch starts here and holds the lock")
    SingleCopy.release()

    // The app's side: a launch that hands over opens nothing and quits without asking.
    app.decideHandOver()
    t.check(app.handOverTo == nil,"Test runs never hand over")
    let project=app.project,file=t.folder.appendingPathComponent("Elsewhere/paper.tex")
    app.handOverTo=systemApp
    t.check(app.application(NSApp,openFile:file.path) && app.handOverFiles == [file] && app.project == project,
            "A file to open is passed on, not opened here")
    t.check(app.applicationShouldTerminate(NSApp) == .terminateNow && !app.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false),
            "Handing over quits at once and never shows a window")
    app.handOverTo=nil;app.handOverFiles=[]
}

private extension Array where Element == String {
    /// Runs `body` with these strings as a NULL-terminated C argument list.
    func withCStrings<R>(_ body:([UnsafeMutablePointer<CChar>?])->R)->R {
        let pointers=map{strdup($0)}+[nil]
        defer{pointers.forEach{free($0)}}
        return body(pointers)
    }
}
