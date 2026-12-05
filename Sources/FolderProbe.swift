import AppKit

/// Answers "is this folder answering?" without letting a stalled file system freeze the main thread.
///
/// A project in iCloud Drive (or on a network or external disk) stops answering when the service
/// behind it stalls: every call that touches it — reading a file, its attributes, a folder listing,
/// even checking that it exists — then waits, sometimes for minutes. On the main thread that freezes
/// Bivio: four freezes on 2026-12-04 waited 80 to 900 seconds on iCloud Drive, and the next launch
/// hung opening the project. So before the main thread touches the project, Bivio asks here.
///
/// The question is asked on a thread of its own and waited for at most `timeout`. A folder that
/// doesn't answer in time counts as stalled. While a question is still unanswered, no second one
/// starts, so a stalled folder holds at most one thread however often Bivio asks.
final class FolderProbe {
    /// What is asked. It returns once the file system has answered, whatever the answer (a missing
    /// folder answers at once). The default reads the folder's attributes, extended attributes
    /// included (the call iCloud Drive stalled on), and lists it. Tests replace it to simulate a stall.
    var ask:(String)->Void = { path in
        let fm=FileManager.default
        _=try? fm.attributesOfItem(atPath:path)
        _=try? fm.contentsOfDirectory(atPath:path)
    }
    private let lock=NSLock()
    private var waiting=Set<String>()
    private var answered:[String:Date]=[:]

    /// True when `folder` answered within `timeout`, or answered less than Tuning.Files.answerReuse ago.
    /// Waits at most `timeout` on the caller's thread.
    func responds(_ folder:URL,timeout:TimeInterval=Tuning.Files.answerTimeout)->Bool {
        let path=folder.path
        lock.lock()
        if waiting.contains(path) {lock.unlock();return false}
        if let last=answered[path],Date().timeIntervalSince(last)<Tuning.Files.answerReuse {lock.unlock();return true}
        waiting.insert(path);lock.unlock()
        let done=DispatchSemaphore(value:0),ask=self.ask
        let thread=Thread { [weak self] in
            ask(path)
            if let self {self.lock.lock();self.waiting.remove(path);self.answered[path]=Date();self.lock.unlock()}
            done.signal()
        }
        thread.name="Bivio.folderProbe";thread.start()
        return done.wait(timeout:.now()+timeout) == .success
    }
    /// Forgets recent answers, so the next question is really asked (tests).
    func forget() {lock.lock();answered=[:];lock.unlock()}
}

extension AppController {
    /// True when the open project's folder answers. Otherwise says so in the status line and returns
    /// false, and the caller leaves the folder alone instead of freezing Bivio.
    func projectFolderAnswers(_ action:String)->Bool {
        guard let project else{return true}
        if folderProbe.responds(project) {
            if folderStalled {folderStalled=false;status.stringValue="\(project.lastPathComponent) is answering again"}
            return true
        }
        folderStalled=true
        status.stringValue="\(action): \(project.lastPathComponent) isn't answering (iCloud Drive or its disk may be stalled). Bivio will try again; your edits stay in the editor."
        return false
    }
    /// Opens a project (a folder or a .tex file) once its folder answers. Until then Bivio stays
    /// usable, says it is waiting, and asks again every Tuning.Projects.externalChangeCheckInterval;
    /// opening something else meanwhile stops the wait. A project that no longer exists opens the
    /// Welcome example instead.
    func openProjectWhenAnswering(_ url:URL) {
        waitingToOpen=url
        guard folderProbe.responds(url.deletingLastPathComponent()) else {
            status.stringValue="Waiting for \(url.lastPathComponent) to answer (iCloud Drive or its disk may be stalled)…"
            Timer.scheduledTimer(withTimeInterval:Tuning.Projects.externalChangeCheckInterval,repeats:false){[weak self] _ in
                guard let self,self.waitingToOpen == url else{return}
                self.openProjectWhenAnswering(url)
            }
            return
        }
        waitingToOpen=nil
        if fm.fileExists(atPath:url.path) {openProject(url)} else {openExample("Welcome")}
    }
}
