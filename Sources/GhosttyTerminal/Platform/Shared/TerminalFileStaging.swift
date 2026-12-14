import Foundation
import UniformTypeIdentifiers

/// Writes pasted or dropped binary/document payloads into a staging directory
/// so programs receive shell-escaped paths they can open.
///
/// Staged files remain until ``staleFileAge`` elapses (swept on write or via
/// ``removeStaleFiles()``), or until the host calls ``removeAllFiles()``.
public enum TerminalFileStaging {
    /// Directory where staged files are written. Defaults to `ghostty-paste`
    /// in the app's temporary directory.
    @MainActor
    public static var directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ghostty-paste", isDirectory: true)

    /// Age after which staged files are removed by ``removeStaleFiles()`` and on write.
    @MainActor
    public static var staleFileAge: TimeInterval = 24 * 60 * 60

    struct Item: @unchecked Sendable {
        let provider: NSItemProvider
        let type: UTType
    }

    private final class Paths: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String?]

        init(count: Int) { values = .init(repeating: nil, count: count) }

        func set(_ path: String?, at index: Int) {
            lock.lock()
            values[index] = path
            lock.unlock()
        }

        var resolved: [String] {
            lock.lock()
            defer { lock.unlock() }
            return values.compactMap(\.self)
        }
    }

    /// Removes staged files older than ``staleFileAge``.
    @MainActor
    public static func removeStaleFiles() {
        sweep(directory, olderThan: staleFileAge)
    }

    /// Removes every staged file.
    @MainActor
    public static func removeAllFiles() {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch CocoaError.fileNoSuchFile {
        } catch {
            TerminalDebugLog.log(.input, "staged files not removed: \(error)")
        }
    }

    /// Requests every provider before returning (drop providers only answer inside `performDrop`).
    @MainActor
    static func stage(_ items: [Item], completion: @escaping @MainActor (String?) -> Void) {
        let directory = directory
        guard prepareDirectory(directory, staleAge: staleFileAge) else {
            completion(nil)
            return
        }
        let group = DispatchGroup()
        let paths = Paths(count: items.count)
        for (index, item) in items.enumerated() {
            group.enter()
            // Copy out before returning; UIKit/AppKit deletes the temporary representation afterward.
            item.provider.loadFileRepresentation(forTypeIdentifier: item.type.identifier) { url, error in
                defer { group.leave() }
                guard let url else {
                    TerminalDebugLog.log(
                        .input,
                        "staging file representation failed type=\(item.type.identifier) error=\(String(describing: error))",
                    )
                    return
                }
                let (name, fileExtension) = fileName(suggested: item.provider.suggestedName, type: item.type)
                let path = store(name: name, extension: fileExtension, in: directory) {
                    try FileManager.default.copyItem(at: url, to: $0)
                }
                paths.set(path, at: index)
            }
        }
        // `@Sendable` prevents inheriting `@MainActor` isolation on the global queue.
        group.notify(queue: .global(qos: .userInitiated)) { @Sendable in
            let resolved = paths.resolved
            TerminalDebugLog.log(.input, "staged \(resolved.count)/\(items.count) file(s)")
            terminalRunOnMain {
                completion(resolved.isEmpty ? nil : resolved.map(TerminalShellEscape.escape).joined(separator: " "))
            }
        }
    }

    @MainActor
    static func stage(
        data: Data,
        name: String,
        type: UTType,
        completion: @escaping @MainActor (String?) -> Void,
    ) {
        let directory = directory
        let staleAge = staleFileAge
        DispatchQueue.global(qos: .userInitiated).async {
            guard prepareDirectory(directory, staleAge: staleAge) else {
                terminalRunOnMain { completion(nil) }
                return
            }
            let path = store(name: name, extension: type.preferredFilenameExtension ?? "bin", in: directory) {
                try data.write(to: $0, options: .atomic)
            }
            terminalRunOnMain { completion(path.map(TerminalShellEscape.escape)) }
        }
    }

    /// Images win over URLs (copied photos register both); text wins over rich-text data types.
    static func fileType(among identifiers: [String]) -> UTType? {
        let types = identifiers.compactMap(UTType.init)
        if let image = types.first(where: { $0.conforms(to: .image) }) { return image }
        if types.contains(where: { $0.conforms(to: .text) }) { return nil }
        // Dynamic types (`dyn.a…`) are pasteboard bookkeeping.
        return types.first { !$0.isDynamic && $0.conforms(to: .data) && !$0.conforms(to: .url) }
    }

    static func fileName(suggested: String?, type: UTType) -> (name: String, extension: String) {
        let preferred = type.preferredFilenameExtension ?? "bin"
        guard let suggested = suggested.map({ $0 as NSString }), suggested.length > 0 else {
            return (type.conforms(to: .image) ? "image" : "file", preferred)
        }
        let existing = suggested.pathExtension
        return (
            existing.isEmpty ? suggested as String : suggested.deletingPathExtension,
            existing.isEmpty ? preferred : existing,
        )
    }

    static func uniqueURL(name: String, extension fileExtension: String, in directory: URL) -> URL {
        let safeName = String(
            name.map { $0 == "/" || $0.isNewline || $0.asciiValue.map { $0 < 0x20 } == true ? "_" : $0 },
        )
        let stamp = Int(Date().timeIntervalSince1970)
        var candidate = directory.appendingPathComponent("\(safeName)-\(stamp).\(fileExtension)")
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(safeName)-\(stamp)-\(counter).\(fileExtension)")
            counter += 1
        }
        return candidate
    }

    private static let storeLock = NSLock()

    static func store(
        name: String,
        extension fileExtension: String,
        in directory: URL,
        write: (URL) throws -> Void,
    ) -> String? {
        storeLock.lock()
        defer { storeLock.unlock() }
        let destination = uniqueURL(name: name, extension: fileExtension, in: directory)
        do {
            try write(destination)
            // Normalize permissions for cross-user shells and stamp mtime so stale sweep measures staging age.
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o644, .modificationDate: Date()],
                ofItemAtPath: destination.path,
            )
            return destination.path
        } catch {
            TerminalDebugLog.log(.input, "staged file write failed: \(error)")
            return nil
        }
    }

    static func prepareDirectory(_ directory: URL, staleAge: TimeInterval) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o755],
            )
        } catch {
            TerminalDebugLog.log(.input, "staging directory unavailable: \(error)")
            return false
        }
        sweep(directory, olderThan: staleAge)
        return true
    }

    static func sweep(_ directory: URL, olderThan age: TimeInterval) {
        let manager = FileManager.default
        let cutoff = Date().addingTimeInterval(-age)
        let contents = (try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
        )) ?? []
        for url in contents {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff {
                try? manager.removeItem(at: url)
            }
        }
    }
}
