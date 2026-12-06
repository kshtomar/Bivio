import AppKit
import PDFKit
import CryptoKit
import Darwin

typealias AgentReply=(Result<[String:Any],Error>)->Void
let agentTextExtensions:Set<String>=["tex","bib","sty","cls","txt","md","m","csv"]
/// What an agent may open in its default app: documents, images and text sources. Never types
/// macOS runs or launches when opened (.terminal, .command, .app, .workflow, .fileloc, …), which a
/// downloaded project could contain.
let agentOpenableExtensions:Set<String>=agentTextExtensions.union(["pdf","png","jpg","jpeg"])
func agentDigest(_ text:String)->String {SHA256.hash(data:Data(text.utf8)).map{String(format:"%02x",$0)}.joined()}

extension AppController {
    func agentState()->[String:Any] {
        var value:[String:Any]=["app":"Bivio","api_version":1,"session_id":session.uuidString,"revision":revision,"dirty":dirty,"building":isBuilding,"auto":auto.state == .on,"selection":["start_utf16":editor.selectedRange().location,"length_utf16":editor.selectedRange().length],"bridge":agentBridge?.path ?? "","build_generation":agentBuildGeneration,"engine":engine.rawValue,"engines":TeXEngine.allCases.filter{$0 == .builtin || texLive?.has($0) == true}.map(\.rawValue)]
        value["importing_pdf"] = pdfImporting
        value["project_path"]=project?.path ?? NSNull();value["main_file"]=main.map{relative($0)} ?? NSNull()
        value["open_file"]=current.map{relative($0)} ?? NSNull()
        value["editor_sha256"]=current == nil ? NSNull() : agentDigest(editor.string)
        value["pdf_path"]=lastGoodPDF?.path ?? NSNull();value["exported_pdf"]=exportedPDF?.path ?? NSNull()
        value["pdf_pages"]=pdf.document?.pageCount ?? 0;value["pdf_page"]=pdf.currentPage.flatMap{pdf.document?.index(for:$0)}.map{$0+1} ?? 0
        value["pdf_current"]=lastCompiledRevision == revision && !dirty
        value["last_build"]=agentBuildResult()
        value["active_view"]=symbolsShown ? "symbols" : packagesShown ? "packages" : "editor"
        value["show_page_number"]=prefs.bool(forKey:"showPageNumber");value["pdf_zoom"]=pdf.scaleFactor;value["pdf_fit"]=zoomFit;value["build_log_visible"]=logVisible
        value["settings_visible"]=settingsWindow?.isVisible == true
        value["settings_pane"]=settingsTabs.selectedTabViewItem?.identifier as? String ?? "compilation"
        value["settings_sha256"]=agentSettingsHash()
        return value
    }
    func agentBuildResult()->[String:Any] {
        guard let result=lastBuildResult else{return ["available":false]}
        return ["available":true,"success":result.success,"cancelled":result.cancelled,"summary":result.explanation.summary,"suggestion":result.explanation.suggestion,"failure":result.failure?.rawValue ?? NSNull(),"seconds":result.seconds,"generation":agentBuildGeneration,"issues":result.issues.map{["file":$0.file,"line":$0.line,"message":$0.message,"severity":$0.severity.rawValue] as [String:Any]},"pdf_path":result.pdf?.path ?? NSNull(),"missing_packages":missingPackages.map{["name":$0.name,"file":$0.file,"installable":$0.available] as [String:Any]}]
    }
    func agentPath(_ value:String?,exists:Bool=true)->URL {
        // Called only after session/project validation; actual validation is throwing below.
        if let value=value {return value.hasPrefix("/") ? URL(fileURLWithPath:value) : project!.appendingPathComponent(value)}
        return current ?? project!.appendingPathComponent("main.tex")
    }
    func agentCanonicalPath(_ file:URL)throws->String {
        var ancestor=file,missing:[String]=[]
        while true {
            if let actual=realpath(ancestor.path,nil) {
                let path=String(cString:actual);free(actual)
                return missing.reversed().reduce(URL(fileURLWithPath:path)){$0.appendingPathComponent($1)}.path
            }
            if (try? fm.attributesOfItem(atPath:ancestor.path)[.type]) as? FileAttributeType == .typeSymbolicLink {throw AgentError("OUTSIDE_PROJECT","Broken symbolic links cannot be used for project file access")}
            let parent=ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else{throw AgentError("INVALID_PATH","Cannot resolve project file path")}
            missing.append(ancestor.lastPathComponent);ancestor=parent
        }
    }
    func agentProjectFile(_ value:String?,exists:Bool=true)throws->URL {
        guard let project=project else{throw AgentError("NO_PROJECT","Open a project first")}
        guard value != nil || current != nil else{throw AgentError("NO_FILE","Specify a project-relative path")}
        if let value=value,value.split(separator:"/",omittingEmptySubsequences:false).contains("..") {throw AgentError("OUTSIDE_PROJECT","Parent traversal is not allowed in project file paths")}
        let file=agentPath(value,exists:exists),resolved=try agentCanonicalPath(file)
        let root=try agentCanonicalPath(project)
        guard resolved.hasPrefix(root+"/"),!resolved.dropFirst(root.count+1).split(separator:"/").contains(where:{projectDataFolders.contains(String($0))}) else {throw AgentError("OUTSIDE_PROJECT","File must be inside the open project, outside internal .bivio files")}
        if exists {
            var directory:ObjCBool=false
            guard fm.fileExists(atPath:file.path,isDirectory:&directory),!directory.boolValue else{throw AgentError("NOT_FOUND","Project file does not exist")}
        }
        // Prefer the app's existing spelling for aliases such as /tmp and /private/tmp.
        for known in [current,main,exportedPDF].compactMap({$0})+files {
            if (try? agentCanonicalPath(known)) == resolved {return known}
        }
        return file
    }
    func agentText(_ file:URL)->String? {
        guard agentTextExtensions.contains(file.pathExtension.lowercased()) else{return nil}
        if current?.standardizedFileURL.path == file.standardizedFileURL.path {return editor.string}
        guard ((try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)<=Tuning.Agents.maxSourceBytes else{return nil}
        return try? String(contentsOf:file,encoding:.utf8)
    }
    func agentRead(_ file:URL)throws->[String:Any] {
        guard let text=agentText(file),text.utf8.count<=Tuning.Agents.maxSourceBytes else{throw AgentError("NOT_TEXT","Use get_file_info for binary files; source text is limited to \(Tuning.Agents.maxSourceBytes/1_000_000) MB")}
        let active=current?.standardizedFileURL.path == file.standardizedFileURL.path
        return ["path":relative(file),"text":text,"sha256":agentDigest(text),"source":active ? "editor" : "disk","dirty":active && dirty,"session_id":session.uuidString,"revision":revision,"offset_encoding":"UTF-16"]
    }
    func agentSafeSave()throws {
        if dirty,let current=current,let disk=try? String(contentsOf:current,encoding:.utf8),disk != loadedText {throw AgentError("DISK_CONFLICT","The open file changed on disk. Resolve it in Bivio before saving or switching files")}
        guard saveCurrent(interactive:false) else{throw AgentError("SAVE_FAILED","Could not save the current file; no dialog was opened")}
    }
    func agentCheckSession(_ args:[String:Any])throws {
        guard args["session_id"] as? String == session.uuidString else{throw AgentError("SESSION_CHANGED","Call get_state and use its current session_id")}
        guard project != nil else{throw AgentError("NO_PROJECT","Open a project first")}
    }
    func agentWaitBuild(session token:UUID,revision expected:Int,expires:Double,done:@escaping AgentReply) {
        if Date().timeIntervalSince1970>expires {done(.failure(AgentError("TIMEOUT","Build wait expired; get_state reports the current build")));return}
        guard session == token else{done(.failure(AgentError("SESSION_CHANGED","Project changed while compiling")));return}
        guard revision == expected else{done(.failure(AgentError("DOCUMENT_CHANGED","Source changed while compiling; read it again before retrying")));return}
        if !isBuilding && !buildAgain {done(.success(agentBuildResult()));return}
        DispatchQueue.main.asyncAfter(deadline:.now()+Tuning.Agents.buildCheckInterval){[weak self] in self?.agentWaitBuild(session:token,revision:expected,expires:expires,done:done)}
    }
    func agentBuild(expires:Double,done:@escaping AgentReply)throws {
        try agentSafeSave();guard main != nil else{throw AgentError("NO_MAIN","Choose a main TeX document first")}
        if let project=project {do {_=try projectBuildsFolder(in:project)} catch {throw AgentError("UNSAFE_BUILD_FOLDER",error.localizedDescription)}}
        let token=session,expected=revision
        requestBuild();agentWaitBuild(session:token,revision:expected,expires:expires,done:done)
    }
    func agentAfterCurrentPDF(expires:Double,done:@escaping AgentReply,action:@escaping ()throws->Void)throws {
        try agentSafeSave()
        if lastGoodPDF != nil,lastCompiledRevision == revision,!isBuilding {try action();return}
        try agentBuild(expires:expires){result in
            switch result {
            case .failure(let error):done(.failure(error))
            case .success(let build):
                if build["cancelled"] as? Bool == true {done(.failure(AgentError("BUILD_CANCELLED","Compilation was stopped before a PDF was produced")));return}
                guard build["success"] as? Bool == true else{done(.failure(AgentError("BUILD_FAILED","PDF action requires a successful build; use get_build_log for diagnostics")));return}
                do {try action()}catch{done(.failure(error))}
            }
        }
    }
    func agentLineIndex(_ text:String,line:Int,column:Int)throws->Int {
        guard line>0,column>0 else{throw AgentError("BAD_POSITION","Line and column are one-based")}
        let ns=text as NSString;var start=0
        if line>1 {for _ in 1..<line {
            guard start<ns.length else{throw AgentError("BAD_POSITION","Line is outside the file")}
            let range=ns.lineRange(for:NSRange(location:start,length:0));start=NSMaxRange(range)
        }}
        let range=ns.lineRange(for:NSRange(location:min(start,ns.length),length:0)),index=start+column-1
        let content=(ns.substring(with:range).trimmingCharacters(in:.newlines)) as NSString
        guard column<=content.length+1,index<=ns.length else{throw AgentError("BAD_POSITION","Column is outside the source line")}
        return index
    }
    func handleAgentCall(_ method:String,params args:[String:Any],expires:Double,done:@escaping AgentReply) {
        do {
            if !["get_state","open_project","create_project","import_pdf"].contains(method) {try agentCheckSession(args)}
            func string(_ key:String)throws->String {guard let value=args[key] as? String else{throw AgentError("INVALID_ARGUMENT","Missing string: \(key)")};return value}
            if try handleAgentFeature(method,args:args,expires:expires,done:done) {return}
            switch method {
            case "get_state":done(.success(agentState()))
            case "open_project":
                let path=try string("path");guard path.hasPrefix("/") else{throw AgentError("INVALID_ARGUMENT","Project path must be absolute")}
                let url=URL(fileURLWithPath:path);var directory:ObjCBool=false
                guard fm.fileExists(atPath:path,isDirectory:&directory),directory.boolValue || url.pathExtension.lowercased() == "tex" else{throw AgentError("NOT_FOUND","Choose an existing project directory or .tex file")}
                let root=directory.boolValue ? url : url.deletingLastPathComponent()
                guard !agentForbiddenProjectRoot(root) else{throw AgentError("FOLDER_NOT_ALLOWED","Agents can't open this folder as a project (a system, home, Library or hidden folder). Ask the user to open it in Bivio.")}
                let open={[self] in
                    do {try agentSafeSave();try migrateProjectStorage(in:root);openProject(url,byAgent:true);done(.success(agentState()))}
                    catch {done(.failure(error))}
                }
                if isTrustedProject(root) {open();return}
                askToOpenForAgent(root){[self] allowed in
                    guard allowed else{done(.failure(AgentError("USER_DECLINED","The user didn't allow opening this folder. Ask them to open it in Bivio themselves.")));return}
                    trustProject(root);open()
                }
            case "import_pdf":
                let input = try string("pdf_path"), destination = try string("project_path")
                guard input.hasPrefix("/"), destination.hasPrefix("/") else { throw AgentError("INVALID_ARGUMENT", "Use absolute PDF and new project paths") }
                let target = URL(fileURLWithPath: destination)
                guard !agentForbiddenProjectRoot(target) else { throw AgentError("FOLDER_NOT_ALLOWED", "Choose a project folder outside system, Library and hidden folders") }
                try beginPDFImport(input: URL(fileURLWithPath: input), destination: target, done: done)
            case "create_project":
                let path=try string("path"),url=URL(fileURLWithPath:path)
                guard path.hasPrefix("/"),!fm.fileExists(atPath:path) else{throw AgentError("ALREADY_EXISTS","Use a new absolute project folder path")}
                guard !agentForbiddenProjectRoot(url) else{throw AgentError("FOLDER_NOT_ALLOWED","Agents can't create a project in a system, Library or hidden folder.")}
                try agentSafeSave();try fm.createDirectory(at:url,withIntermediateDirectories:true)
                try AppController.starter.write(to:url.appendingPathComponent("main.tex"),atomically:true,encoding:.utf8)
                trustProject(url);openProject(url,byAgent:true);done(.success(agentState()))
            case "list_files":
                refreshFiles();done(.success(["files":try files.map{file -> [String:Any] in
                    let attrs=try fm.attributesOfItem(atPath:file.path)
                    return ["path":relative(file),"extension":file.pathExtension.lowercased(),"bytes":(attrs[.size] as? NSNumber)?.int64Value ?? 0,"editable":agentTextExtensions.contains(file.pathExtension.lowercased()),"main":file.path == main?.path]
                },"session_id":session.uuidString]))
            case "read_file":done(.success(try agentRead(agentProjectFile(args["path"] as? String))))
            case "open_file":
                let file=try agentProjectFile(args["path"] as? String)
                try agentSafeSave();selectFile(file);done(.success(agentState()))
            case "apply_edit":
                let file=try agentProjectFile(args["path"] as? String)
                guard let text=agentText(file),agentDigest(text) == (try string("expected_sha256")) else{throw AgentError("CONTENT_CONFLICT","File contents changed; call read_file again")}
                guard let edits=args["edits"] as? [[String:Any]],!edits.isEmpty,edits.count<=Tuning.Agents.maxEditsPerCall else{throw AgentError("INVALID_ARGUMENT","Provide 1–\(Tuning.Agents.maxEditsPerCall) UTF-16 edits")}
                let ns=text as NSString
                func validBoundary(_ index:Int)->Bool {
                    guard index>0,index<ns.length else{return true}
                    let unit=ns.character(at:index),before=ns.character(at:index-1)
                    return !(unit>=0xDC00 && unit<=0xDFFF && before>=0xD800 && before<=0xDBFF)
                }
                var replacements:[(NSRange,String)]=[]
                for edit in edits {
                    guard let start=edit["start_utf16"] as? Int,let length=edit["length_utf16"] as? Int,let replacement=edit["text"] as? String,start>=0,length>=0,start<=ns.length,length<=ns.length-start,
                          validBoundary(start),validBoundary(start+length),Range(NSRange(location:start,length:length),in:text) != nil else{throw AgentError("INVALID_RANGE","Edit range must fit the text and Unicode character boundaries")}
                    replacements.append((NSRange(location:start,length:length),replacement))
                }
                replacements.sort{$0.0.location<$1.0.location}
                for i in replacements.indices.dropFirst() where NSMaxRange(replacements[i-1].0)>replacements[i].0.location || replacements[i-1].0.location == replacements[i].0.location {throw AgentError("OVERLAPPING_EDITS","Edits must not overlap or share a start offset")}
                let result=NSMutableString(string:text)
                for (range,replacement) in replacements.reversed(){result.replaceCharacters(in:range,with:replacement)}
                guard result.length<=Tuning.Agents.maxSourceBytes else{throw AgentError("TOO_LARGE","Edited source exceeds \(Tuning.Agents.maxSourceBytes/1_000_000) MB")}
                if current?.path != file.path {try agentSafeSave();selectFile(file)}
                guard current?.path == file.path else{throw AgentError("OPEN_FAILED","Could not activate source file")}
                editor.insertText(result as String,replacementRange:NSRange(location:0,length:(editor.string as NSString).length))
                done(.success(try agentRead(file)))
            case "save_file":try agentSafeSave();done(.success(agentState()))
            case "create_file":
                let file=try agentProjectFile(try string("path"),exists:false)
                guard agentTextExtensions.contains(file.pathExtension.lowercased()),!fm.fileExists(atPath:file.path) else{throw AgentError("ALREADY_EXISTS","Choose a new text-source filename")}
                let content=args["text"] as? String ?? "";guard content.utf8.count<=Tuning.Agents.maxSourceBytes else{throw AgentError("TOO_LARGE","Source exceeds \(Tuning.Agents.maxSourceBytes/1_000_000) MB")}
                try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                try content.write(to:file,atomically:true,encoding:.utf8);refreshFiles();revision += 1
                if let project=project {fingerprints=snapshot(project)}
                done(.success(try agentRead(file)))
            case "compile":try agentBuild(expires:expires,done:done)
            case "cancel_build":cancelBuild();done(.success(agentState()))
            case "get_build_log":done(.success(["build":agentBuildResult(),"log":String(savedLog.suffix(Tuning.Agents.maxBuildLogCharacters))]))
            case "export_pdf":
                try agentAfterCurrentPDF(expires:expires,done:done){[self] in
                    let destination=try exportPDFFile();done(.success(["path":destination.path,"bytes":try fm.attributesOfItem(atPath:destination.path)[.size] ?? 0,"state":agentState()]))
                }
            case "rename_file":
                let file=try agentProjectFile(try string("path"));try agentSafeSave()
                let target=try renameProjectFile(file,to:try string("new_name"));done(.success(["path":relative(target),"state":agentState()]))
            case "duplicate_file":
                let file=try agentProjectFile(try string("path"));try agentSafeSave()
                let target=try duplicateProjectFile(file);done(.success(["path":relative(target),"state":agentState()]))
            case "get_file_info":
                let file=try agentProjectFile(try string("path")),attrs=try fm.attributesOfItem(atPath:file.path)
                var result:[String:Any]=["path":relative(file),"absolute_path":file.path,"bytes":attrs[.size] ?? 0,"description":try fileInfoText(file)]
                for (key,value) in [("created",attrs[.creationDate]),("modified",attrs[.modificationDate])] {if let date=value as? Date {result[key]=ISO8601DateFormatter().string(from:date)}}
                if file.pathExtension.lowercased() == "pdf",let doc=PDFDocument(url:file) {
                    result["pages"]=doc.pageCount
                    result["pdf_metadata"]=(doc.documentAttributes ?? [:]).reduce(into:[String:String]()){dict,pair in dict[String(describing:pair.key)]=String(describing:pair.value)}
                }
                done(.success(result))
            case "set_main_document":
                guard !isBuilding else{throw AgentError("BUILDING","Wait for compilation before changing the main file")}
                let file=try agentProjectFile(try string("path"));guard file.pathExtension.lowercased() == "tex" else{throw AgentError("NOT_TEX","Main document must be a .tex file")}
                try agentSafeSave();let sender=NSMenuItem();sender.representedObject=file;contextSetMain(sender);done(.success(agentState()))
            case "set_options":
                var zoom:Double?
                let fit=args["pdf_zoom"] as? String == "fit"
                if let value=args["pdf_zoom"] {
                    guard pdf.document != nil else{throw AgentError("NO_PDF","Open or compile a PDF before changing its zoom")}
                    if !fit {guard let scale=value as? Double,scale.isFinite,Tuning.Preview.zoomRange.contains(scale) else{throw AgentError("INVALID_ARGUMENT","pdf_zoom must be fit or a scale from \(Tuning.Preview.zoomRange.lowerBound) to \(Tuning.Preview.zoomRange.upperBound)")};zoom=scale}
                }
                if args["build_log"] != nil && !(args["build_log"] is Bool) {throw AgentError("INVALID_ARGUMENT","build_log must be boolean")}
                if args["auto"] != nil {try agentSafeSave()}
                // "offline" is still accepted and ignored: builds never download, installs need the Install button.
                if let value=args["auto"] as? Bool {try agentSafeSave();auto.state=value ? .on : .off;autoChanged()}
                if let raw=args["engine"] as? String {
                    guard let choice=TeXEngine(rawValue:raw) else {throw AgentError("BAD_ENGINE","engine must be one of: \(TeXEngine.allCases.map(\.rawValue).joined(separator:", "))")}
                    guard !isBuilding,!isInstalling else {throw AgentError("BUILDING","Wait for compilation to finish before changing the compiler")}
                    try agentSafeSave()
                    guard setEngine(choice) else {throw AgentError("ENGINE_UNAVAILABLE","\(choice.title) needs TeX Live, which wasn't found on this Mac")}
                }
                if fit {fitPDF()} else if let zoom {zoomFit=false;pdf.autoScales=false;pdf.scaleFactor=zoom}
                if let visible=args["build_log"] as? Bool {setLogVisible(visible)}
                done(.success(agentState()))
            case "reveal_file":let file=try agentProjectFile(try string("path"));NSWorkspace.shared.activateFileViewerSelecting([file]);done(.success(["path":file.path]))
            case "open_external":let file=try agentProjectFile(try string("path"))
                guard agentOpenableExtensions.contains(file.pathExtension.lowercased()) else{throw AgentError("UNSAFE_FILE_TYPE","Agents can open only PDFs, images and text sources in their default app; .\(file.pathExtension) files could run code. Ask the user to open it.")}
                guard NSWorkspace.shared.open(file) else{throw AgentError("OPEN_FAILED","Could not open file in its default application")};done(.success(["path":file.path]))
            case "get_pdf_text":
                guard let doc=viewingFile == nil ? pdf.document : lastGoodPDF.flatMap({PDFDocument(url:$0)}) else{throw AgentError("NO_PDF","Compile a document first")}
                if let page=args["page"] as? Int {
                    guard page>0,let value=doc.page(at:page-1) else{throw AgentError("BAD_PAGE","Page is outside the PDF")}
                    done(.success(["page":page,"text":String((value.string ?? "").prefix(Tuning.Agents.maxPDFTextCharacters))]))
                } else {done(.success(["pages":doc.pageCount,"text":String((doc.string ?? "").prefix(Tuning.Agents.maxPDFTextCharacters))]))}
            case "jump_to_pdf":
                let file=try agentProjectFile(args["path"] as? String)
                guard let text=agentText(file),let line=args["line"] as? Int else{throw AgentError("INVALID_ARGUMENT","Specify a text file and source line")}
                let index=try agentLineIndex(text,line:line,column:args["column"] as? Int ?? 1)
                try agentAfterCurrentPDF(expires:expires,done:done){[self] in performForward(file:file,index:index,completion:done)}
            case "jump_to_source":
                guard let number=args["page"] as? Int,let x=args["x"] as? Double,let y=args["y"] as? Double,x.isFinite,y.isFinite else{throw AgentError("INVALID_ARGUMENT","Supply page and PDF x/y coordinates (points, bottom-left origin)")}
                try agentAfterCurrentPDF(expires:expires,done:done){[self] in
                    guard number>0,let page=pdf.document?.page(at:number-1),page.bounds(for:.mediaBox).contains(NSPoint(x:x,y:y)) else{throw AgentError("BAD_POSITION","Point is outside the PDF page")}
                    navigateToSource(page:page,point:NSPoint(x:x,y:y),completion:done)
                }
            default:throw AgentError("UNKNOWN_METHOD","Unknown Bivio method: \(method)")
            }
        } catch {done(.failure(error))}
    }
}

extension AppController {
    /// Folders the user opened in Bivio, or allowed an agent to open. Agents open these
    /// without asking; any other folder needs the user's OK first (askToOpenForAgent).
    func isTrustedProject(_ root:URL)->Bool {(prefs.stringArray(forKey:"trustedProjects") ?? []).contains(Sandbox.real(root))}
    func trustProject(_ root:URL) {
        let path=Sandbox.real(root)
        prefs.set(Array(([path]+(prefs.stringArray(forKey:"trustedProjects") ?? []).filter{$0 != path}).prefix(Tuning.Projects.rememberedProjects)),forKey:"trustedProjects")
    }
    /// Folders an agent may never open or create a project in, even with the user's OK: the disk
    /// root, the home folder and the folders above it, system folders, hidden folders in the home
    /// folder (~/.ssh, ~/.config) and ~/Library, except its cloud-synced folders (iCloud Drive,
    /// Dropbox and the like). The user can still open any of them in Bivio.
    func agentForbiddenProjectRoot(_ root:URL)->Bool {
        let path=Sandbox.real(root),home=Sandbox.real(URL(fileURLWithPath:NSHomeDirectory(),isDirectory:true))
        if path == "/" || (home+"/").hasPrefix(path+"/") {return true}
        for system in ["/System","/Library","/Applications","/usr","/bin","/sbin","/private/etc","/private/var/db","/private/var/root","/cores","/dev"]
        where path == system || path.hasPrefix(system+"/") {return true}
        if path == "/Volumes" || path == "/private" || path == "/private/var" {return true}
        guard path.hasPrefix(home+"/") else{return false}
        let parts=path.dropFirst(home.count+1).split(separator:"/").map(String.init)
        if parts.first?.hasPrefix(".") == true {return true}
        if parts.first == "Library" {return !(parts.count>2 && ["Mobile Documents","CloudStorage"].contains(parts[1]))}
        return false
    }
    /// Asks the user, in a sheet whose default button declines, whether an agent may open a
    /// folder they haven't opened in Bivio.
    func askToOpenForAgent(_ root:URL,_ answer:@escaping (Bool)->Void) {
        if let agentProjectApproval {agentProjectApproval(root,answer);return}
        let alert=NSAlert()
        alert.messageText="Let an agent open “\(root.lastPathComponent)”?"
        alert.informativeText="An AI agent connected to Bivio wants to open \(root.path) as a project. It could then read the text files and PDFs in that folder, and Bivio would compile it. Allow this only if you asked the agent to work on this folder."
        alert.addButton(withTitle:"Don't Open");alert.addButton(withTitle:"Open Project")
        NSApp.activate(ignoringOtherApps:true);window.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for:window){answer($0 == .alertSecondButtonReturn)}
    }
}
