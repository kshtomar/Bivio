import AppKit

extension AppController {
    func agentSettingsValues()->[String:Any] {
        let p=EditorPreferences.load(prefs)
        return ["font_name":p.fontName,"font_size":p.fontSize,"color_scheme":p.scheme,"line_spacing":p.lineHeight,"package_reading_size":Double(packageReadingSize),"default_engine":defaultEngine.rawValue,"project_engine":engine.rawValue,"auto":auto.state == .on,"show_page_number":prefs.bool(forKey:"showPageNumber"),
                "shortcuts":LatexShortcut.all.map{item -> [String:Any] in let b=shortcutBinding(item.id);return ["command":item.id,"key":b.key,"modifiers":agentModifierNames(b.flags)]}]
    }
    func agentSettingsHash()->String {
        let data=try! JSONSerialization.data(withJSONObject:agentSettingsValues(),options:[.sortedKeys])
        return agentDigest(String(decoding:data,as:UTF8.self))
    }
    func agentModifierNames(_ flags:NSEvent.ModifierFlags)->[String] {
        [(NSEvent.ModifierFlags.command,"command"),(.control,"control"),(.option,"option"),(.shift,"shift")].filter{flags.contains($0.0)}.map{$0.1}
    }
    func agentSettings()->[String:Any] {
        ["values":agentSettingsValues(),"settings_sha256":agentSettingsHash(),"session_id":session.uuidString,
         "choices":["fonts":["System Monospaced"]+NSFontManager.shared.availableFonts.filter{NSFont(name:$0,size:13)?.isFixedPitch == true}.sorted(),"color_schemes":EditorPreferences.schemes,"font_size_min":10,"font_size_max":32,"line_spacing":[1,1.25,1.5,2],"available_engines":TeXEngine.allCases.filter{$0 == .builtin || texLive?.has($0) == true}.map(\.rawValue)],
         "scopes":["project_engine":"current project","auto":"app","show_page_number":"app","default_engine":"new projects; existing project settings take precedence","appearance":"all projects","shortcuts":"app"]]
    }
    func agentCheckSettings(_ args:[String:Any])throws {
        guard args["expected_settings_sha256"] as? String == agentSettingsHash() else {throw AgentError("SETTINGS_CONFLICT","Settings changed; call get_settings again before updating")}
    }
    func agentSelection(_ args:[String:Any])throws->(URL,NSRange) {
        guard let current,current.pathExtension.lowercased() == "tex" else{throw AgentError("NOT_TEX","Open the target .tex file first")}
        guard args["expected_sha256"] as? String == agentDigest(editor.string) else{throw AgentError("CONTENT_CONFLICT","The live source changed; call read_file again")}
        let ns=editor.string as NSString
        guard let start=args["start_utf16"] as? Int,let length=args["length_utf16"] as? Int,start>=0,length>=0,start<=ns.length,length<=ns.length-start,
              Range(NSRange(location:start,length:length),in:editor.string) != nil else{throw AgentError("INVALID_RANGE","Selection must fit the source and Unicode boundaries")}
        return (current,NSRange(location:start,length:length))
    }
    func agentSymbol(_ symbol:LibrarySymbol)->[String:Any] {
        ["id":symbol.id,"command":symbol.command,"package":symbol.package,"imports":symbol.imports,"font_encoding":symbol.fontenc,"math":symbol.math,"text":symbol.text,"has_handwriting_examples":symbol.samples>0]
    }
    func agentPackage(_ p:CatalogPackage,installed provided:Set<String>?=nil)->[String:Any] {
        let installed=provided ?? packages.installedFiles()
        return ["name":p.n,"summary":p.c,"description":p.d,"topics":p.visibleTopics,"files":p.f,"dependencies":p.dep,"license":p.l ?? "","version":p.v ?? "",
                "imports":p.styles.map{"\\usepackage{\($0)}"}+p.classes.map{"\\documentclass{\($0)}"},"installed_files":p.f.filter{installed.contains($0)},"ctan_url":"https://ctan.org/pkg/\(p.n)"]
    }
    @discardableResult func handleAgentFeature(_ method:String,args:[String:Any],expires:Double,done:@escaping AgentReply)throws->Bool {
        switch method {
        case "get_settings":done(.success(agentSettings()))
        case "set_settings":
            try agentCheckSettings(args)
            guard let patch=args["settings"] as? [String:Any],!patch.isEmpty else{throw AgentError("INVALID_ARGUMENT","Provide a nonempty settings patch")}
            let allowed:Set<String>=["font_name","font_size","color_scheme","line_spacing","package_reading_size","default_engine","project_engine","auto","show_page_number"]
            guard Set(patch.keys).isSubset(of:allowed) else{throw AgentError("INVALID_ARGUMENT","Unknown setting")}
            var appearance=EditorPreferences.load(prefs)
            if let name=patch["font_name"] {guard let name=name as? String,name == "System Monospaced" || NSFont(name:name,size:13)?.isFixedPitch == true else{throw AgentError("INVALID_ARGUMENT","Choose an installed monospaced font from get_settings")};appearance.fontName=name}
            func number(_ key:String,_ range:ClosedRange<Double>)throws->Double? {
                guard let value=patch[key] else{return nil}
                guard let n=value as? Double,n.isFinite,range.contains(n) else{throw AgentError("INVALID_ARGUMENT","Invalid \(key)")};return n
            }
            if let size=try number("font_size",Double(Tuning.Editing.fontSizes.lowerBound)...Double(Tuning.Editing.fontSizes.upperBound)) {guard size.rounded() == size else{throw AgentError("INVALID_ARGUMENT","Font size must be a whole point size")};appearance.fontSize=size}
            if let scheme=patch["color_scheme"] {guard let scheme=scheme as? String,EditorPreferences.schemes.contains(scheme) else{throw AgentError("INVALID_ARGUMENT","Unknown color scheme")};appearance.scheme=scheme}
            if let spacing=try number("line_spacing",1...2) {guard [1,1.25,1.5,2].contains(spacing) else{throw AgentError("INVALID_ARGUMENT","Choose 1, 1.25, 1.5 or 2 for line spacing")};appearance.lineHeight=spacing}
            let reading=try number("package_reading_size",Double(Tuning.Editing.fontSizes.lowerBound)...Double(Tuning.Editing.fontSizes.upperBound))
            if let reading,reading.rounded() != reading {throw AgentError("INVALID_ARGUMENT","Reading size must be a whole point size")}
            func choice(_ key:String)throws->TeXEngine? {
                guard let value=patch[key] else{return nil}
                guard let value=value as? String,let engine=TeXEngine(rawValue:value) else{throw AgentError("BAD_ENGINE","Unknown compiler")}
                guard engine == .builtin || texLive?.has(engine) == true else{throw AgentError("ENGINE_UNAVAILABLE","Choose an available engine from get_settings")};return engine
            }
            let defaults=try choice("default_engine"),projectChoice=try choice("project_engine")
            if patch["auto"] != nil && !(patch["auto"] is Bool) {throw AgentError("INVALID_ARGUMENT","auto must be boolean")}
            if patch["show_page_number"] != nil && !(patch["show_page_number"] is Bool) {throw AgentError("INVALID_ARGUMENT","show_page_number must be boolean")}
            if projectChoice != nil {guard !isBuilding,!isInstalling else{throw AgentError("BUILDING","Wait before changing the project compiler")}}
            if patch["auto"] != nil || projectChoice != nil {try agentSafeSave()}
            if !Set(patch.keys).isDisjoint(with:["font_name","font_size","color_scheme","line_spacing"]) {prefs.set(try JSONEncoder().encode(appearance),forKey:EditorPreferences.key);applyEditorPreferences()}
            if let reading {prefs.set(reading,forKey:"packageReadingSize");packageBrowser?.refreshReadingSize()}
            if let defaults {prefs.set(defaults.rawValue,forKey:"defaultCompiler")}
            if let projectChoice {_ = setEngine(projectChoice)}
            if let value=patch["auto"] as? Bool {auto.state=value ? .on : .off;autoChanged()}
            if let value=patch["show_page_number"] as? Bool {prefs.set(value,forKey:"showPageNumber");pageNumberMenuItem.state=value ? .on : .off;updatePage()}
            fillDefaultEngineMenu();editorSettings?.sync();done(.success(agentSettings()))
        case "list_shortcuts":
            done(.success(["shortcuts":LatexShortcut.all.map{item -> [String:Any] in let binding=shortcutBinding(item.id);return ["command":item.id,"title":item.title,"description":item.detail,"key":binding.key,"modifiers":agentModifierNames(binding.flags),"display":binding.title,"default_key":item.defaultBinding.key,"default_modifiers":agentModifierNames(item.defaultBinding.flags)]},"settings_sha256":agentSettingsHash()]))
        case "set_shortcut":
            try agentCheckSettings(args)
            guard let id=args["command"] as? String else{throw AgentError("INVALID_ARGUMENT","Specify a shortcut command")}
            if args["reset_to_default"] as? Bool == true {
                guard args["key"] == nil,args["modifiers"] == nil else{throw AgentError("INVALID_ARGUMENT","Reset does not take a binding")}
                if id == "all" {prefs.removeObject(forKey:"latexShortcuts");refreshShortcutMenus()}
                else {guard let item=LatexShortcut.all.first(where:{$0.id == id}) else{throw AgentError("INVALID_ARGUMENT","Unknown shortcut command")};if let error=setShortcut(id,item.defaultBinding) {throw AgentError("SHORTCUT_CONFLICT",error)}}
            } else {
                guard let key=args["key"] as? String,let names=args["modifiers"] as? [String] else{throw AgentError("INVALID_ARGUMENT","Provide key and modifiers, or reset_to_default")}
                let known:[String:NSEvent.ModifierFlags]=["command":.command,"control":.control,"option":.option,"shift":.shift]
                guard names.allSatisfy({known[$0] != nil}),Set(names).count == names.count else{throw AgentError("INVALID_ARGUMENT","Invalid modifier names")}
                let flags=names.reduce(NSEvent.ModifierFlags()){$0.union(known[$1]!)}
                guard (key.isEmpty && flags.isEmpty) || ((flags.contains(.command) || flags.contains(.control)) && key == key.lowercased() && key.count == 1 && (key == "\r" || key.unicodeScalars.allSatisfy{(32...126).contains(Int($0.value))})) else{throw AgentError("INVALID_ARGUMENT","Use a lowercase ASCII key or carriage return, with Command/Control. Empty key and modifiers clear it")}
                if let error=setShortcut(id,KeyBinding(key,flags)) {throw AgentError("SHORTCUT_CONFLICT",error)}
            }
            for (id,recorder) in shortcutSettings?.recorders ?? [:] {recorder.recording=false;recorder.binding=shortcutBinding(id)}
            done(.success(agentSettings()))
        case "execute_latex_command":
            guard let id=args["command"] as? String,id != "compile",LatexShortcut.all.contains(where:{$0.id == id}) else{throw AgentError("INVALID_ARGUMENT","Use a command from list_shortcuts; compile has its own tool")}
            let (file,range)=try agentSelection(args);showEditorTab();editor.setSelectedRange(range);performLatexCommand(id);done(.success(try agentRead(file)))
        case "activate_view":
            guard let view=args["view"] as? String else{throw AgentError("INVALID_ARGUMENT","Specify a view")}
            switch view {case "editor":showEditorTab();window.makeKeyAndOrderFront(nil)
            case "packages":showPackagesTab();window.makeKeyAndOrderFront(nil)
            case "symbols":guard symbolLibrary != nil else{throw AgentError("SYMBOL_LIBRARY","Symbol library unavailable")};showSymbolsTab();window.makeKeyAndOrderFront(nil)
            case "settings":showSettings();if let pane=args["pane"] as? String {guard ["compilation","editor","shortcuts"].contains(pane) else{throw AgentError("INVALID_ARGUMENT","Unknown settings pane")};settingsTabs.selectTabViewItem(withIdentifier:pane)}
            default:throw AgentError("INVALID_ARGUMENT","Unknown view")}
            done(.success(agentState()))
        case "search_packages":
            guard let catalog else{throw AgentError("CATALOG_UNAVAILABLE","Package catalog unavailable")}
            let results=catalog.search(args["query"] as? String ?? "",topic:args["topic"] as? String)
            let limit=max(1,min(Tuning.Agents.maxSearchResults,args["limit"] as? Int ?? Tuning.Agents.defaultSearchResults)),installed=packages.installedFiles()
            done(.success(["total":results.count,"packages":results.prefix(limit).map{agentPackage($0.package,installed:installed)}]))
        case "get_package":
            guard let catalog,let name=args["name"] as? String,let package=catalog.package(named:name) else{throw AgentError("NOT_FOUND","Package not found")}
            done(.success(agentPackage(package)))
        case "search_symbols":
            guard let library=symbolLibrary else{throw AgentError("SYMBOL_LIBRARY","Symbol library unavailable")}
            let matches=library.search(args["query"] as? String ?? "",limit:max(1,min(Tuning.Agents.maxSearchResults,args["limit"] as? Int ?? Tuning.Agents.defaultSearchResults)))
            done(.success(["symbols":matches.map{agentSymbol(library.symbols[$0.index])},"catalog_count":library.symbols.count]))
        case "recognize_symbol":
            guard let library=symbolLibrary,let raw=args["strokes"] as? [[[String:Double]]],!raw.isEmpty,raw.count<=Tuning.Agents.maxStrokes,raw.allSatisfy({!$0.isEmpty && $0.count<=Tuning.Agents.maxPointsPerStroke}) else{throw AgentError("INVALID_ARGUMENT","Provide 1–\(Tuning.Agents.maxStrokes) strokes with 1–\(Tuning.Agents.maxPointsPerStroke) points each")}
            let strokes=try raw.map{stroke in try stroke.map{point -> InkPoint in guard let x=point["x"],let y=point["y"],x.isFinite,y.isFinite,abs(x)<=Tuning.Agents.maxCoordinate,abs(y)<=Tuning.Agents.maxCoordinate else{throw AgentError("INVALID_ARGUMENT","Coordinates must be finite and within ±\(Int(Tuning.Agents.maxCoordinate))")};return InkPoint(x:x,y:y)}}
            let limit=max(1,min(Tuning.Agents.maxSymbolMatches,args["limit"] as? Int ?? Tuning.Agents.defaultSymbolMatches)),token=session
            DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                let matches=library.recognize(strokes,limit:limit)
                DispatchQueue.main.async {guard let self else{return};guard self.session == token else{done(.failure(AgentError("SESSION_CHANGED","Project changed during recognition")));return};guard Date().timeIntervalSince1970<expires else{done(.failure(AgentError("TIMEOUT","Recognition deadline expired")));return}
                    done(.success(["matches":matches.map{match -> [String:Any] in var result=self.agentSymbol(library.symbols[match.index]);result["distance"]=match.score;return result},"scoring":"Lower distance means a closer shape; scores are not probabilities","offline":true]))
                }
            }
        case "insert_symbol":
            guard let library=symbolLibrary,let id=args["symbol_id"] as? String,let symbol=library.symbols.first(where:{$0.id == id}) else{throw AgentError("NOT_FOUND","Use a symbol_id returned by search_symbols or recognize_symbol")}
            let format=args["format"] as? String ?? "automatic",formats=["automatic":0,"command_only":1,"inline_math":2]
            guard let mode=formats[format] else{throw AgentError("INVALID_ARGUMENT","Unknown symbol insertion format")}
            let (file,range)=try agentSelection(args);let anchor=SymbolInsertionAnchor(file:file,session:session,revision:revision,range:range)
            showEditorTab();try insertLibrarySymbol(symbol,anchor:anchor,format:mode);done(.success(try agentRead(file)))
        default:return false
        }
        return true
    }
}
