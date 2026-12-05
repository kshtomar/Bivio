import Foundation

/// The built-in compiler's cache (Application Support/Bivio/TeXCache) starts as a copy of the seed
/// in the app (Contents/Resources/TeXCache: the core LaTeX files and fonts, see
/// scripts/texcache_audit.py). A newer Bivio may ship a fuller seed, so at each launch the files
/// the seed has and the cache lacks are copied in. Nothing in the cache is replaced or removed:
/// packages installed since stay as they are. Files go only into folders of the same bundle
/// (bundles/data/<digest>), so a cache made from another bundle never gets mixed files.
enum TeXCacheSeed {
    /// Copies the whole seed when there is no cache yet; otherwise fills in what the cache lacks.
    /// Returns how many items it copied (a first copy is one). Throws only if a first copy fails.
    @discardableResult static func apply(seed: URL, to cache: URL) throws -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: seed.path) else { return 0 }
        guard fm.fileExists(atPath: cache.path) else {
            try fm.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: seed, to: cache)
            return 1
        }
        var copied = 0
        let seedData = seed.appendingPathComponent("bundles/data"), cacheData = cache.appendingPathComponent("bundles/data")
        for folder in children(of: seedData) where isFolder(folder) {
            let target = cacheData.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
            guard isFolder(target) else { continue }
            let have = Set((try? fm.contentsOfDirectory(atPath: target.path)) ?? [])
            for file in children(of: folder) where !have.contains(file.lastPathComponent) && !file.lastPathComponent.hasPrefix(".") {
                // Plain files only: a link in the seed would point outside the cache.
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                if (try? fm.copyItem(at: file, to: target.appendingPathComponent(file.lastPathComponent))) != nil { copied += 1 }
            }
        }
        return copied
    }
    private static func children(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey])) ?? []
    }
    private static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}
