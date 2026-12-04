import Foundation

/// Older names for a project's data folder, oldest first: .folio (the app's first name) and
/// .workbench (LaTeX Workbench). Each is merged into .bivio when the project opens.
let legacyProjectFolders = [".folio", ".workbench"]
/// Project data folders agents and listings must leave alone, current and legacy.
let projectDataFolders = Set([".bivio"] + legacyProjectFolders)

/// Legacy metadata is migrated before loading a project. Preflight the whole merge so
/// a conflicting manifest or recovery copy never gets silently replaced.
func migrateProjectStorage(in root: URL) throws {
    for name in legacyProjectFolders { try migrateProjectStorage(in: root, from: name) }
}

private func migrateProjectStorage(in root: URL, from legacyName: String) throws {
    let fm = FileManager.default
    let legacy = root.appendingPathComponent(legacyName)
    let current = root.appendingPathComponent(".bivio")
    func kind(_ url: URL) throws -> FileAttributeType? {
        do { return try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return nil }
    }
    func conflict(_ url: URL) -> NSError {
        NSError(domain: "Bivio", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "Project data could not be migrated safely at \(url.path). Resolve conflicting files or symbolic links in \(legacyName) and .bivio before reopening. No conflicting file was overwritten."])
    }
    func validate(_ source: URL, _ destination: URL) throws {
        guard let sourceKind = try kind(source) else { return }
        guard sourceKind == .typeDirectory || sourceKind == .typeRegular else { throw conflict(source) }
        let destinationKind = try kind(destination)
        if let destinationKind, destinationKind != sourceKind { throw conflict(destination) }
        if sourceKind == .typeDirectory {
            for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                try validate(child, destination.appendingPathComponent(child.lastPathComponent))
            }
        } else if destinationKind != nil {
            guard try Data(contentsOf: source, options: .mappedIfSafe) == Data(contentsOf: destination, options: .mappedIfSafe) else { throw conflict(destination) }
        }
    }
    func merge(_ source: URL, _ destination: URL) throws {
        if try kind(destination) == nil { try fm.moveItem(at: source, to: destination); return }
        if try kind(source) == .typeDirectory {
            for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                try merge(child, destination.appendingPathComponent(child.lastPathComponent))
            }
        }
        try fm.removeItem(at: source) // Empty directories or byte-identical duplicates only.
    }
    if let currentKind = try kind(current), currentKind != .typeDirectory { throw conflict(current) }
    guard try kind(legacy) != nil else { return }
    try validate(legacy, current)
    try merge(legacy, current)
}

/// The folder builds go in, <project>/.bivio/builds, created if missing. A downloaded project
/// could ship `.bivio/builds` as a symbolic link to a folder elsewhere, and builds would then be
/// written there, so this refuses anything on that path that is a link, isn't a folder, or belongs
/// to another user.
func projectBuildsFolder(in root: URL) throws -> URL {
    let fm = FileManager.default
    let data = root.appendingPathComponent(".bivio"), builds = data.appendingPathComponent("builds")
    for folder in [data, builds] {
        // attributesOfItem describes a symbolic link itself, without following it.
        if let attributes = try? fm.attributesOfItem(atPath: folder.path) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
                throw NSError(domain: "Bivio", code: 2, userInfo: [NSLocalizedDescriptionKey:
                    "Didn't compile: \(folder.path) is a link or not a folder of yours, so Bivio won't write builds there. Remove it and compile again."])
            }
        } else {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
    }
    return builds
}

/// True when `file` lies inside `root`, with symbolic links and ".." resolved on both.
func isInsideProject(_ file: URL, root: URL) -> Bool {
    Sandbox.real(file).hasPrefix(Sandbox.real(root) + "/")
}

/// LaTeX Workbench was renamed Bivio. The first time Bivio starts, the old support folder
/// (package cache, installed packages, example copies) moves to Bivio's, unless Bivio already has
/// one, and the old settings are copied without replacing any Bivio already has. Paths that
/// pointed into the old folder are rewritten. Runs once.
/// Settings domains saved by Bivio under its earlier app IDs, io.github.<account>.bivio. The app ID is
/// now local.bivio.editor; macOS keeps settings per ID, so the earlier ones are found by name in the
/// user's Preferences folder (no account name needs to appear here) and copied once.
func earlierAppIDSettingsDomains(in preferences: URL) -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: preferences.path)) ?? []
    return names.filter { $0.hasPrefix("io.github.") && $0.hasSuffix(".bivio.plist") }.map { String($0.dropLast(".plist".count)) }.sorted()
}
/// Copies settings from earlier app IDs that the current one doesn't have yet. Runs once.
func migrateEarlierAppIDSettings(_ domains: [[String: Any]], prefs: UserDefaults) {
    guard !prefs.bool(forKey: "migratedFromEarlierAppID") else { return }
    for domain in domains { for (key, value) in domain where prefs.object(forKey: key) == nil { prefs.set(value, forKey: key) } }
    prefs.set(true, forKey: "migratedFromEarlierAppID")
}

func migrateRenamedApp(oldSupport old: URL, newSupport new: URL, oldSettings: [String: Any]?, prefs: UserDefaults) {
    let fm = FileManager.default
    guard !prefs.bool(forKey: "migratedFromLaTeXWorkbench") else { return }
    let moved = !fm.fileExists(atPath: new.path) && fm.fileExists(atPath: old.path)
        && (try? fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil
        && (try? fm.moveItem(at: old, to: new)) != nil
    for (key, value) in oldSettings ?? [:] where prefs.object(forKey: key) == nil { prefs.set(value, forKey: key) }
    if moved {
        let rebase = { (path: String) -> String in path.hasPrefix(old.path + "/") ? new.path + path.dropFirst(old.path.count) : path }
        if let last = prefs.string(forKey: "lastProject") { prefs.set(rebase(last), forKey: "lastProject") }
        if let trusted = prefs.stringArray(forKey: "trustedProjects") { prefs.set(trusted.map(rebase), forKey: "trustedProjects") }
    }
    prefs.set(true, forKey: "migratedFromLaTeXWorkbench")
}
