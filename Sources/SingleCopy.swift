import AppKit

/// One Bivio at a time, and the installed one.
///
/// A Mac can hold several copies of Bivio: the installed one, and a build in each source checkout
/// (scripts/build.sh makes one in build/, and so does each extra worktree). macOS knows them all by
/// the same app ID, and they share the settings, the last project and Agent/bivio.sock. It also
/// keeps one privacy permission per app ID, tied to the signature of one copy. Two copies running
/// together fight over all of these. On 2026-12-04 an old build opened from the Mac beside the
/// installed Bivio; both reopened the project in Documents, and each "Allow" gave the permission
/// to one copy and took it from the other, which asked again at once: 42 prompts in four minutes.
///
/// So an ordinary launch (opening Bivio or a file from Finder, Spotlight, the Dock or `open`) hands
/// over and quits, before it touches any project, when:
/// - another Bivio is running (it holds the running lock): that one opens the files and comes to the
///   front, whichever copy it is;
/// - this copy is a build outside an Applications folder, and an installed Bivio of the same or a
///   newer build exists: the installed one opens instead. A newer build (a change being tried out)
///   starts as asked, and so does any build with --this-copy.
/// Test runs and launches with Bivio's other command-line options (--project, --agent-socket, --test)
/// are deliberate: they start as asked and leave the lock alone.
enum SingleCopy {

    /// Runs this copy even where an installed Bivio would open instead. It still hands over to a
    /// Bivio that is already running: quit that one first.
    static let thisCopyOption = "--this-copy"

    /// An ordinary launch has no Bivio options, or only --this-copy. (Bivio's options start with
    /// two dashes; macOS's own, such as -NSDocumentRevisionsDebugMode, with one.)
    static func isOrdinaryLaunch(_ arguments:[String])->Bool {
        !arguments.dropFirst().contains{$0.hasPrefix("--") && $0 != thisCopyOption}
    }

    // MARK: The running lock

    enum Claim:Equatable {case claimed,heldBy(pid_t),unavailable}
    /// The open lock file while this Bivio holds the lock. The lock lasts as long as it is open, and
    /// macOS releases it when Bivio quits or crashes. Opened close-on-exec, so compiles and helpers
    /// that outlive Bivio never keep it.
    private static var held:Int32 = -1

    /// Takes the running lock (Running.lock in `folder`) and writes this process's ID in it, or says
    /// which process holds it. `unavailable` when the lock file can't be used, or the Bivio holding
    /// it hasn't written its ID within `wait`.
    static func claim(in folder:URL,wait:TimeInterval=Tuning.Launch.runningCopyWait)->Claim {
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let fd=open(folder.appendingPathComponent("Running.lock").path,O_RDWR|O_CREAT|O_CLOEXEC,0o600)
        guard fd >= 0 else{return .unavailable}
        if flock(fd,LOCK_EX|LOCK_NB) == 0 {
            let id=Array("\(getpid())\n".utf8)
            _=ftruncate(fd,0);_=pwrite(fd,id,id.count,0)
            release();held=fd
            return .claimed
        }
        defer{close(fd)}
        // The running Bivio writes its ID right after taking the lock.
        let deadline=Date().addingTimeInterval(wait)
        repeat {
            var bytes=[UInt8](repeating:0,count:32)
            let count=pread(fd,&bytes,bytes.count,0)
            if count > 0,let pid=pid_t(String(decoding:bytes[..<count],as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)),pid > 0 {
                return .heldBy(pid)
            }
            usleep(20_000)
        } while Date() < deadline
        return .unavailable
    }
    /// Lets go of the running lock (before handing over to the installed copy, and in tests).
    static func release() {if held >= 0 {close(held);held = -1}}

    // MARK: The installed copy

    /// Installed: inside /Applications or ~/Applications (scripts/install.sh uses ~/Applications).
    static func isInstalled(_ app:URL,home:URL=FileManager.default.homeDirectoryForCurrentUser)->Bool {
        let path=app.standardizedFileURL.path
        return path.hasPrefix("/Applications/") || path.hasPrefix(home.standardizedFileURL.appendingPathComponent("Applications").path+"/")
    }
    /// The installed copy a build hands over to: one with a build number at least this copy's (the
    /// newest if several). Nil when this copy is installed itself, or nothing installed is as new.
    static func installedCopy(for me:URL,build:Int,among copies:[(url:URL,build:Int)],home:URL=FileManager.default.homeDirectoryForCurrentUser)->URL? {
        guard !isInstalled(me,home:home) else{return nil}
        return copies.filter{isInstalled($0.url,home:home) && $0.build >= build && $0.url.standardizedFileURL != me.standardizedFileURL}
            .max{$0.build < $1.build}?.url
    }
    /// The app's build number (CFBundleVersion), 0 when unreadable.
    static func buildNumber(of app:URL)->Int {
        let info=NSDictionary(contentsOf:app.appendingPathComponent("Contents/Info.plist"))
        return Int(info?["CFBundleVersion"] as? String ?? "") ?? 0
    }
    /// Copies of this app on the Mac: those macOS knows, and the usual installed places.
    static func knownCopies(of identifier:String)->[(url:URL,build:Int)] {
        let home=FileManager.default.homeDirectoryForCurrentUser
        var urls=NSWorkspace.shared.urlsForApplications(withBundleIdentifier:identifier)
        urls += [home.appendingPathComponent("Applications/Bivio.app"),URL(fileURLWithPath:"/Applications/Bivio.app")]
        var seen=Set<String>()
        return urls.compactMap { url in
            let path=url.standardizedFileURL.path
            guard seen.insert(path).inserted,
                  let info=NSDictionary(contentsOf:url.appendingPathComponent("Contents/Info.plist")),
                  info["CFBundleIdentifier"] as? String == identifier else{return nil}
            return (url,buildNumber(of:url))
        }
    }

    // MARK: Deciding and handing over

    /// The app an ordinary launch of this copy hands over to, or nil to start here (then this
    /// process holds the running lock, unless it is unavailable).
    static func handOverTarget(arguments:[String],lockFolder:URL,me:URL=Bundle.main.bundleURL,
                               copies:(()->[(url:URL,build:Int)])? = nil)->URL? {
        guard isOrdinaryLaunch(arguments) else{return nil}
        var claim=claim(in:lockFolder)
        if case .heldBy(let pid)=claim {
            if let running=NSRunningApplication(processIdentifier:pid),!running.isTerminated,let url=running.bundleURL {return url}
            claim=self.claim(in:lockFolder)   // that Bivio just quit: try once more
            if case .heldBy(let pid)=claim,let url=NSRunningApplication(processIdentifier:pid)?.bundleURL {return url}
        }
        guard !arguments.contains(thisCopyOption) else{return nil}
        let identifier=Bundle(url:me)?.bundleIdentifier ?? Bundle.main.bundleIdentifier ?? ""
        guard let installed=installedCopy(for:me,build:buildNumber(of:me),among:copies?() ?? knownCopies(of:identifier)) else{return nil}
        release()   // the installed copy takes the lock when it starts
        return installed
    }

    /// Opens `app` with `files`: a copy already running comes to the front and opens them. Calls
    /// `done` on the main thread with nil, or the error if the app couldn't be opened.
    static func pass(_ files:[URL],to app:URL,done:@escaping (Error?)->Void) {
        let target=app.standardizedFileURL
        if let running=NSWorkspace.shared.runningApplications.first(where:{$0.processIdentifier != getpid() && $0.bundleURL?.standardizedFileURL == target}) {
            NSApp.yieldActivation(to:running)
        }
        let configuration=NSWorkspace.OpenConfiguration();configuration.activates=true
        let finish:(NSRunningApplication?,Error?)->Void = {_,error in DispatchQueue.main.async{done(error)}}
        if files.isEmpty {NSWorkspace.shared.openApplication(at:app,configuration:configuration,completionHandler:finish)}
        else {NSWorkspace.shared.open(files,withApplicationAt:app,configuration:configuration,completionHandler:finish)}
    }
}

extension AppController {
    /// Called before AppKit delivers files to open: decides whether this launch goes to another Bivio.
    func decideHandOver() {
        guard AppController.testRoot == nil else{return}
        handOverTo=SingleCopy.handOverTarget(arguments:ProcessInfo.processInfo.arguments,lockFolder:support)
    }
    /// Passes the launch and its files to `app`, then quits. If that fails, starts here after all.
    func handOver(to app:URL) {
        SingleCopy.pass(handOverFiles,to:app) { [weak self] error in
            guard let self else{return}
            guard let error else {NSApp.terminate(nil);return}
            fputs("Bivio: couldn't pass this launch to \(app.path) (\(error.localizedDescription)); starting this copy instead\n",stderr)
            let files=handOverFiles
            handOverTo=nil;handOverFiles=[]
            _=SingleCopy.claim(in:support)
            applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
            if let file=files.last {openProject(file)}
        }
    }
}
