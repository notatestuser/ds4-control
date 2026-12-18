import Foundation

/// Exact, generation-scoped cleanup for the pre-1214 V4.1 weights. Discovery is read-only;
/// removal accepts only the paths shown in the native confirmation alert. No shared HF
/// cache glob or current-generation file is eligible.
enum Flash41LegacyStorage {
    struct CleanupError: LocalizedError {
        let failures: [String]
        let removed: [URL]

        var errorDescription: String? {
            "Some old V4.1 data could not be deleted. You can retry in Settings.\n"
                + failures.joined(separator: "\n")
        }
    }

    private static let hfDirectory = ".cache/huggingface/download"
    private static let legacyMXFP4Prefix = "DeepSeek-V4.1-Flash-1017-MXFP4-experts"
    private static let legacyMXFP4Target = "DeepSeek-V4.1-Flash-1017-MXFP4-experts.gguf"
    private static let oldCacheNames = [
        "kv-flash-41", "kv-flash-41-1017", "kv-flash-41-1017-q2", "kv-flash-41-1017-mxfp4",
    ]
    private static let sidecarSuffixes = [
        "", ".verified", ".part", ".part.dl", ".assembling", ".assembling.json",
        ".assembling.json.tmp",
    ]

    static func candidates(ggufDirectory: URL, cacheDirectory: URL) -> [URL] {
        let fm = FileManager.default
        var paths = artifactNames.map { ggufDirectory.appendingPathComponent($0) }
        let hf = ggufDirectory.appendingPathComponent(hfDirectory, isDirectory: true)
        // Do not enumerate a symlinked HF cache directory (or any symlinked ancestor).
        if hasSafeParent(hf.appendingPathComponent("placeholder"), root: ggufDirectory),
            let items = try? fm.contentsOfDirectory(at: hf, includingPropertiesForKeys: nil)
        {
            // FileManager may canonicalize /var to /private/var for enumerated children.
            // Keep the explicitly configured root spelling so eligibility and confirmation
            // use the same paths without resolving a candidate's own symlink.
            paths += items.filter { isAssociatedHFArtifact($0.lastPathComponent) }
                .map { hf.appendingPathComponent($0.lastPathComponent) }
        }
        paths += oldCacheNames.map { cacheDirectory.appendingPathComponent($0, isDirectory: true) }
        return paths.filter { attributes($0) != nil }.sorted { $0.path < $1.path }
    }

    /// Allocated bytes where available, so a sparse native-download partial does not claim
    /// its entire preallocated logical size as reclaimable disk space. Symlinks are never
    /// traversed while estimating the cache directory.
    static func totalBytes(for urls: [URL]) -> Int64 {
        urls.reduce(0) { total, url in
            let (next, overflow) = total.addingReportingOverflow(allocatedBytes(url))
            return overflow ? Int64.max : next
        }
    }

    /// Identity of a confirmed path at review time. Cleanup re-checks this before deleting
    /// so a checkpoint or staging file replaced while the dialog was open requires a fresh
    /// review instead of silently discarding newer resumable progress.
    struct FileIdentity: Equatable {
        let exists: Bool
        let size: Int64
        let modified: Date?
        let inode: UInt64?
    }

    static func identities(for urls: [URL]) -> [String: FileIdentity] {
        var identities: [String: FileIdentity] = [:]
        for url in urls { collectIdentities(for: url, into: &identities) }
        return identities
    }

    /// Directory attributes alone miss in-place writes to existing descendants (a KV
    /// session file keeps the directory's size/mtime/inode unchanged). Snapshot every
    /// descendant so a changed file requires fresh confirmation. Symlinked directories
    /// are not traversed.
    private static func collectIdentities(
        for url: URL, into identities: inout [String: FileIdentity]
    ) {
        let key = url.standardizedFileURL.path
        guard let values = attributes(url) else {
            identities[key] = FileIdentity(exists: false, size: 0, modified: nil, inode: nil)
            return
        }
        identities[key] = FileIdentity(
            exists: true,
            size: (values[.size] as? NSNumber)?.int64Value ?? 0,
            modified: values[.modificationDate] as? Date,
            inode: (values[.systemFileNumber] as? NSNumber)?.uint64Value)
        guard values[.type] as? FileAttributeType == .typeDirectory else { return }
        let children =
            (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil))
            ?? []
        for child in children { collectIdentities(for: child, into: &identities) }
    }

    /// The supervisor rechecks the process/state gate immediately before calling this.
    /// Revalidate each confirmed path and its parent chain before removal; partial failures
    /// are collected rather than hiding a failed path or preventing the rest from finishing.
    static func remove(
        candidates confirmedURLs: [URL], ggufDirectory: URL, cacheDirectory: URL,
        removeItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) throws {
        var failures: [String] = []
        var removed: [URL] = []
        var seen = Set<String>()
        // A 1017 MXFP4 downloader holds this lock across shard downloads and assembly.
        // Acquire it before touching any of its artifacts so cleanup cannot unlink the
        // staging file, journal, or lock out from under an active writer.
        let assemblyLock = try acquireLegacyAssemblyLock(
            for: confirmedURLs, ggufDirectory: ggufDirectory)
        defer { assemblyLock?.release() }
        for candidate in confirmedURLs {
            let url = candidate.standardizedFileURL
            guard seen.insert(url.path).inserted else { continue }
            guard isEligible(url, ggufDirectory: ggufDirectory, cacheDirectory: cacheDirectory) else {
                failures.append("\(url.path): this path is outside the old V4.1 storage list.")
                continue
            }
            guard let values = attributes(url) else { continue }  // removed since confirmation
            let isOldCache = oldCacheNames.contains(url.lastPathComponent)
            let root = isOldCache ? cacheDirectory : ggufDirectory
            guard hasSafeParent(url, root: root), values[.type] as? FileAttributeType != .typeSymbolicLink else {
                failures.append("\(url.path): a symbolic link prevents safe cleanup.")
                continue
            }
            if values[.type] as? FileAttributeType == .typeDirectory, !isOldCache {
                failures.append("\(url.path): expected an old download file, found a directory.")
                continue
            }
            do {
                try removeItem(url)
                removed.append(url)
            } catch {
                failures.append("\(url.path): \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty { throw CleanupError(failures: failures, removed: removed) }
    }

    private static var artifactNames: Set<String> {
        Set(
            Quant.legacyFlash41Filenames.flatMap { name in
                sidecarSuffixes.flatMap { suffix in [name + suffix, name + suffix + ".lock"] }
            }
        )
        // Never unlink the 1017 assembly lock: flock ownership belongs to its inode, so a
        // replacement lock file would let another process enter the critical section.
        .filter { $0 != legacyMXFP4Target + ".assembling.lock" }
    }

    private static func acquireLegacyAssemblyLock(
        for urls: [URL], ggufDirectory: URL
    ) throws -> GGUFShardAssembler.AssemblyLock? {
        let target = ggufDirectory.appendingPathComponent(legacyMXFP4Target)
        let touchesAssembly = urls.contains { url in
            url.lastPathComponent.hasPrefix(legacyMXFP4Prefix) && attributes(url) != nil
        }
        guard touchesAssembly else { return nil }
        do {
            return try GGUFShardAssembler.acquireLock(target: target)
        } catch {
            throw CleanupError(
                failures: [
                    "\(target.path): another process is downloading or assembling the 1017 MXFP4 weights. Stop it before cleanup."
                ],
                removed: [])
        }
    }

    private static func isAssociatedHFArtifact(_ name: String) -> Bool {
        Quant.legacyFlash41Filenames.contains { filename in
            if name == filename + ".metadata" || name == filename + ".lock"
                || name == filename + ".incomplete"
            {
                return true
            }
            // HF local-dir downloads name resumable blobs `<filename>.<etag>.incomplete`.
            // Bind the complete old filename and require a hash-shaped ETag; an unrelated
            // .incomplete file is never selected merely because it shares this directory.
            let prefix = filename + "."
            let suffix = ".incomplete"
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
            let digest = name.dropFirst(prefix.count).dropLast(suffix.count)
            return (digest.count == 40 || digest.count == 64)
                && digest.allSatisfy { $0.isASCII && $0.isHexDigit }
        }
    }

    private static func isEligible(_ url: URL, ggufDirectory: URL, cacheDirectory: URL) -> Bool {
        let gguf = ggufDirectory.standardizedFileURL
        let cache = cacheDirectory.standardizedFileURL
        if oldCacheNames.contains(where: { url.path == cache.appendingPathComponent($0).path }) {
            return true
        }
        if url.deletingLastPathComponent().path == gguf.path { return artifactNames.contains(url.lastPathComponent) }
        let hf = gguf.appendingPathComponent(hfDirectory).standardizedFileURL
        return url.deletingLastPathComponent().path == hf.path && isAssociatedHFArtifact(url.lastPathComponent)
    }

    /// The explicitly configured root may itself live on another disk. All descendants
    /// between that root and a candidate must be real directories, never links elsewhere.
    private static func hasSafeParent(_ url: URL, root: URL) -> Bool {
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let parent = url.deletingLastPathComponent().standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        guard parent.path == rootPath || parent.path.hasPrefix(rootPath + "/") else { return false }
        let relative = String(parent.path.dropFirst(rootPath.count))
        let expectedParent = URL(fileURLWithPath: canonicalRoot.path + relative).standardizedFileURL
        return parent.resolvingSymlinksInPath().path == expectedParent.path
    }

    private static func attributes(_ url: URL) -> [FileAttributeKey: Any]? {
        // attributesOfItem uses lstat semantics: a dangling symbolic link is still visible
        // and will produce a retryable refusal instead of following it during cleanup.
        try? FileManager.default.attributesOfItem(atPath: url.path)
    }

    private static func allocatedBytes(_ url: URL) -> Int64 {
        guard let attrs = attributes(url), let type = attrs[.type] as? FileAttributeType,
            type != .typeSymbolicLink
        else { return 0 }
        if type == .typeDirectory {
            guard let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            else {
                return 0
            }
            return totalBytes(for: items)
        }
        guard type == .typeRegular else { return 0 }
        let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
        return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? values?.fileSize ?? 0)
    }
}
