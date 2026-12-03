import Foundation

/// Legacy metadata is migrated before loading a project. Preflight the whole merge so
/// a conflicting manifest or recovery copy never gets silently replaced.
func migrateProjectStorage(in root: URL) throws {
    let fm = FileManager.default
    let legacy = root.appendingPathComponent(".folio")
    let current = root.appendingPathComponent(".workbench")
    func kind(_ url: URL) throws -> FileAttributeType? {
        do { return try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return nil }
    }
    func conflict(_ url: URL) -> NSError {
        NSError(domain: "LaTeXWorkbench", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "Project data could not be migrated safely at \(url.path). Resolve conflicting files or symbolic links in .folio and .workbench before reopening. No conflicting file was overwritten."])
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
