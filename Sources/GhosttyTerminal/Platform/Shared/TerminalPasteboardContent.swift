import Foundation
import UniformTypeIdentifiers

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// Reads pasteboard payloads for the terminal: file URLs as shell-escaped paths,
/// other URLs and strings verbatim, and (on UIKit) raw image/document data staged via
/// ``TerminalFileStaging``.
public enum TerminalPasteboardContent {
    /// Matches Ghostty's `getOpinionatedStringContents`: URLs first (file URLs shell-escaped),
    /// then the string, dropping iOS 17+ synthetic `public.url` coercions of scheme-like text
    /// such as `Worker: 04`.
    static func text(string: String?, urls: [URL]) -> String? {
        let urls = urls.filter { url in
            url.isFileURL || string.map { !isReading(of: $0, url) } ?? true
        }
        if !urls.isEmpty {
            return urls
                .map { $0.isFileURL ? TerminalShellEscape.escape($0.path) : $0.absoluteString }
                .joined(separator: " ")
        }
        guard let string, !string.isEmpty else { return nil }
        return string
    }

    private static func isReading(of string: String, _ url: URL) -> Bool {
        let urlText = (url.absoluteString.removingPercentEncoding ?? url.absoluteString)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawText = (string.removingPercentEncoding ?? string)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return urlText == rawText
    }

    #if canImport(UIKit)
        /// Directory where pasted data without a file path is staged.
        /// Forwards to ``TerminalFileStaging/directory``.
        @MainActor
        public static var fileDirectory: URL {
            get { TerminalFileStaging.directory }
            set { TerminalFileStaging.directory = newValue }
        }

        static func hasContent(_ pasteboard: UIPasteboard = .general) -> Bool {
            hasText(in: pasteboard)
                || pasteboard.hasImages
                || TerminalFileStaging.fileType(among: pasteboard.types) != nil
        }

        static func text(from pasteboard: UIPasteboard = .general) -> String? {
            let general = pasteboard.hasURLs ? (pasteboard.urls ?? []) : []
            // `hasURLs`/`urls` omit `public.file-url` (Finder on Catalyst, Files on iOS), so read it separately.
            let files = general.contains(where: \.isFileURL) ? [] : fileURLs(in: pasteboard)
            let urls = files + general
            if !urls.isEmpty {
                TerminalDebugLog.log(.input, "paste resolved \(urls.count) url(s), \(files.count) file url(s)")
            }
            return text(string: pasteboard.hasStrings ? pasteboard.string : nil, urls: urls)
        }

        /// Uses detection-only pasteboard queries to avoid triggering the iOS paste prompt.
        static func hasText(in pasteboard: UIPasteboard = .general) -> Bool {
            pasteboard.hasStrings
                || pasteboard.hasURLs
                || pasteboard.contains(pasteboardTypes: [UTType.fileURL.identifier])
        }

        static func fileURLs(in pasteboard: UIPasteboard) -> [URL] {
            pasteboard.items.compactMap { item -> URL? in
                switch item[UTType.fileURL.identifier] {
                case let url as URL: url
                case let data as Data: URL(dataRepresentation: data, relativeTo: nil)
                case let string as String: URL(string: string)
                default: nil
                }
            }
            .filter(\.isFileURL)
        }

        @MainActor
        static func files(
            from pasteboard: UIPasteboard = .general,
            completion: @escaping @MainActor (String?) -> Void,
        ) {
            let items = pasteboard.itemProviders.compactMap { provider in
                TerminalFileStaging.fileType(among: provider.registeredTypeIdentifiers)
                    .map { TerminalFileStaging.Item(provider: provider, type: $0) }
            }
            guard items.isEmpty else {
                TerminalFileStaging.stage(items, completion: completion)
                return
            }
            // Fallback when the pasteboard advertises an image without an item provider.
            guard pasteboard.hasImages else {
                completion(nil)
                return
            }
            let encoded = [UTType.png, .jpeg, .heic].lazy
                .compactMap { type in
                    pasteboard.data(forPasteboardType: type.identifier).map { (data: $0, type: type) }
                }
                .first
            if let encoded {
                TerminalFileStaging.stage(data: encoded.data, name: "image", type: encoded.type, completion: completion)
            } else if let data = pasteboard.image?.pngData() {
                TerminalFileStaging.stage(data: data, name: "image", type: .png, completion: completion)
            } else {
                completion(nil)
            }
        }

    #elseif canImport(AppKit)
        static func text(from pasteboard: NSPasteboard = .general) -> String? {
            text(
                string: pasteboard.string(forType: .string),
                urls: (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? [],
            )
        }

        static func hasText(in pasteboard: NSPasteboard = .general) -> Bool {
            pasteboard.availableType(from: [.string]) != nil
                || pasteboard.canReadObject(forClasses: [NSURL.self])
        }
    #endif
}

enum TerminalShellEscape {
    /// Matches Ghostty's `Shell.escape`. Works on scalars (not graphemes) because a combining
    /// mark after a space folds into one `Character`, yet the shell still splits on the space.
    private static let escapedCharacters: Set<Unicode.Scalar> = [
        "\\", " ", "(", ")", "[", "]", "{", "}", "<", ">", "\"", "'", "`",
        "!", "#", "$", "&", ";", "|", "*", "?", "\t",
    ]

    static func escape(_ string: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in string.unicodeScalars {
            if escapedCharacters.contains(scalar) {
                result.append("\\")
            }
            result.append(scalar)
        }
        return String(result)
    }
}
