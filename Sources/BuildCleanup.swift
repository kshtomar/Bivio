import AppKit

/// Build → Delete Old Builds…: removes the project's earlier build folders (.bivio/builds/…, each
/// with the compiler log, PDF and helper files). The build shown in the preview is kept, so the
/// PDF, source ↔ PDF navigation and the next one-pass compile keep working. Builds are made again
/// whenever the project compiles; Bivio already keeps at most Tuning.Projects.keptBuilds of them.
extension AppController {
    /// Build folders other than the one the preview shows.
    func oldBuildFolders()->[URL] {
        guard let project,let builds=try? projectBuildsFolder(in:project) else{return []}
        let shown=lastGoodPDF.map{Sandbox.real($0.deletingLastPathComponent())}
        return ((try? fm.contentsOfDirectory(at:builds,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey])) ?? []).filter {
            let info=try? $0.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            return info?.isDirectory == true && info?.isSymbolicLink != true && Sandbox.real($0) != shown
        }
    }
    /// Bytes the files under `folder` take.
    func diskSize(of folder:URL)->Int64 {
        guard let walker=fm.enumerator(at:folder,includingPropertiesForKeys:[.totalFileAllocatedSizeKey,.fileSizeKey]) else{return 0}
        var total:Int64=0
        for case let url as URL in walker {
            let values=try? url.resourceValues(forKeys:[.totalFileAllocatedSizeKey,.fileSizeKey])
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }
    @objc func deleteOldBuilds() {
        guard project != nil else {status.stringValue="Open a project first";return}
        guard !isBuilding else {status.stringValue="Wait for the current compilation to finish, then delete old builds";return}
        let old=oldBuildFolders()
        guard !old.isEmpty else {status.stringValue="No old builds to delete";return}
        let bytes=old.reduce(Int64(0)){$0+diskSize(of:$1)}
        let size=ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
        let confirmed:Bool
        if let confirmBuildCleanup {confirmed=confirmBuildCleanup(old.count,bytes)}
        else {
            let alert=NSAlert()
            alert.messageText="Delete \(old.count) old build\(old.count == 1 ? "" : "s")?"
            alert.informativeText="They take up \(size) in this project's .bivio/builds folder: compiler logs, PDFs and helper files from earlier compiles. The build shown in the preview is kept, so the PDF and source ↔ PDF navigation keep working. New builds are made whenever you compile. Your source files and exported PDFs aren't touched."
            alert.addButton(withTitle:"Delete Builds");alert.addButton(withTitle:"Cancel")
            confirmed=alert.runModal() == .alertFirstButtonReturn
        }
        guard confirmed else{return}
        var deleted=0
        for folder in old where (try? fm.removeItem(at:folder)) != nil {deleted += 1}
        status.stringValue=deleted == old.count ? "Deleted \(deleted) old build\(deleted == 1 ? "" : "s") (\(size))" : "Deleted \(deleted) of \(old.count) old builds"
    }
}
