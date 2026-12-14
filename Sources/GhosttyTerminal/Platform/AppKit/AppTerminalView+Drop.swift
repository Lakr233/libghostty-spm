//
//  AppTerminalView+Drop.swift
//  libghostty-spm
//

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit
    import Foundation
    import UniformTypeIdentifiers

    extension AppTerminalView {
        static let dropTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string] + imageDropTypes

        /// Image types accepted in priority order; TIFF is converted to PNG.
        static let imageDropTypes: [NSPasteboard.PasteboardType] = [
            .png,
            NSPasteboard.PasteboardType(UTType.jpeg.identifier),
            NSPasteboard.PasteboardType(UTType.gif.identifier),
            NSPasteboard.PasteboardType(UTType.webP.identifier),
            .tiff,
        ]

        enum DropPayload {
            case text(String)
            case image(NSPasteboard.PasteboardType)
        }

        func dropPayload(from pasteboard: NSPasteboard) -> DropPayload? {
            let files = (pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true],
            ) as? [URL]) ?? []
            if !files.isEmpty {
                guard acceptsFileDrops else { return nil }
                return TerminalPasteboardContent.text(string: nil, urls: files).map(DropPayload.text)
            }
            // Browser image drags also carry a URL; prefer the image when file drops are enabled.
            if acceptsFileDrops, let type = pasteboard.availableType(from: Self.imageDropTypes) {
                return .image(type)
            }
            let urls = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
            return TerminalPasteboardContent.text(
                string: pasteboard.string(forType: .string),
                urls: urls,
            ).map(DropPayload.text)
        }

        override open func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            dropPayload(from: sender.draggingPasteboard) == nil ? [] : .copy
        }

        override open func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            dropPayload(from: sender.draggingPasteboard) == nil ? [] : .copy
        }

        override open func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            let pasteboard = sender.draggingPasteboard
            switch dropPayload(from: pasteboard) {
            case let .text(text):
                TerminalDebugLog.log(.input, "drop text bytes=\(text.utf8.count)")
                return surface?.pasteWithProtection(text: text) ?? false
            case let .image(type):
                guard let (data, utType) = Self.encodedImage(in: pasteboard, type: type) else { return false }
                TerminalFileStaging.stage(data: data, name: "image", type: utType) { [weak self] path in
                    guard let self, let path else {
                        TerminalDebugLog.log(.input, "drop skipped: the image could not be staged")
                        return
                    }
                    TerminalDebugLog.log(.input, "drop image bytes=\(data.count)")
                    _ = surface?.pasteWithProtection(text: path)
                }
                return true
            case nil:
                return false
            }
        }

        static func encodedImage(
            in pasteboard: NSPasteboard,
            type: NSPasteboard.PasteboardType,
        ) -> (Data, UTType)? {
            guard let data = pasteboard.data(forType: type) else { return nil }
            guard type == .tiff else {
                return UTType(type.rawValue).map { (data, $0) }
            }
            guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else {
                return nil
            }
            return (png, .png)
        }
    }
#endif
