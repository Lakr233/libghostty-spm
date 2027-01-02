//
//  TerminalController+Callbacks.swift
//  libghostty-spm
//

import Foundation
import GhosttyKit

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

func terminalControllerWakeupCallback(userdata: UnsafeMutableRawPointer?) {
    guard let userdata else { return }
    let controller = Unmanaged<TerminalController>.fromOpaque(userdata).takeUnretainedValue()
    // Main-thread wakeups come from inside a tick or C call; tick inline.
    if Thread.isMainThread {
        MainActor.assumeIsolated { controller.handleWakeup() }
        return
    }
    guard controller.wakeupGate.claim() else { return }
    DispatchQueue.main.async {
        controller.wakeupGate.release()
        MainActor.assumeIsolated { controller.handleWakeup() }
    }
}

func terminalControllerActionCallback(
    appPtr: ghostty_app_t,
    target: ghostty_target_s,
    action: ghostty_action_s,
) -> Bool {
    guard let appUserdata = ghostty_app_userdata(appPtr) else { return false }

    if action.tag == GHOSTTY_ACTION_RELOAD_CONFIG {
        let controller = Unmanaged<TerminalController>.fromOpaque(appUserdata).takeUnretainedValue()
        let soft = action.action.reload_config.soft
        guard Thread.isMainThread else {
            terminalRunOnMain { _ = controller.handleReloadConfigAction(target: target, soft: soft) }
            return false
        }
        return MainActor.assumeIsolated {
            controller.handleReloadConfigAction(target: target, soft: soft)
        }
    }

    guard target.tag == GHOSTTY_TARGET_SURFACE,
          let surfacePtr = target.target.surface,
          let bridgePtr = ghostty_surface_userdata(surfacePtr)
    else { return false }

    let bridge = Unmanaged<TerminalCallbackBridge>.fromOpaque(bridgePtr).takeUnretainedValue()
    guard Thread.isMainThread else {
        terminalRunOnMain { _ = bridge.handleAction(action) }
        return false
    }
    return MainActor.assumeIsolated { bridge.handleAction(action) }
}

func terminalControllerCloseSurfaceCallback(
    userdata: UnsafeMutableRawPointer?,
    processAlive: Bool,
) {
    guard let userdata else { return }
    let bridge = Unmanaged<TerminalCallbackBridge>.fromOpaque(userdata).takeUnretainedValue()
    terminalRunOnMain {
        bridge.handleClose(processAlive: processAlive)
    }
}

func terminalControllerWriteClipboardCallback(
    userdata: UnsafeMutableRawPointer?,
    clipboard: ghostty_clipboard_e,
    contents: UnsafePointer<ghostty_clipboard_content_s>,
    contentsLen: Int,
    confirm: Bool,
) {
    // Ignore selection clipboard writes (advertised only so copy-on-select avoids the system pasteboard).
    guard clipboard == GHOSTTY_CLIPBOARD_STANDARD else { return }

    // Contents are binary-safe with explicit length, not NUL-terminated.
    let payloads = copyClipboardContents(contents, count: contentsLen)
    guard !payloads.isEmpty else { return }

    TerminalDebugLog.log(
        .input,
        "clipboard write count=\(payloads.count) mimes=\(payloads.map(\.mime).joined(separator: ",")) confirm=\(confirm)",
    )

    guard confirm else {
        terminalRunOnMain { setPasteboardString(payloads) }
        return
    }
    guard let userdata else { return }
    let bridge = Unmanaged<TerminalCallbackBridge>.fromOpaque(userdata).takeUnretainedValue()
    let text = firstTextRepresentation(in: payloads) ?? ""
    terminalRunOnMain {
        bridge.handleClipboardConfirmation(contents: text, kind: .osc52Write) { allowed in
            TerminalDebugLog.log(.input, allowed ? "clipboard write allowed" : "clipboard write denied")
            guard allowed else { return }
            setPasteboardString(payloads)
        }
    }
}

func terminalControllerReadClipboardCallback(
    userdata: UnsafeMutableRawPointer?,
    clipboard _: ghostty_clipboard_e,
    statePtr: UnsafeMutableRawPointer,
    mimes: UnsafePointer<UnsafePointer<CChar>>,
    mimesLen: Int,
    listAvailable: Bool,
) -> ghostty_clipboard_read_result_e {
    guard let userdata else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }

    let bridge = Unmanaged<TerminalCallbackBridge>.fromOpaque(userdata).takeUnretainedValue()
    guard bridge.rawSurface != nil else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }

    let requestedMimes = copyMimeList(mimes, count: mimesLen)
    // Mode 5522 list requests only query available MIME types without reading data.
    let wantsListOnly = mimesLen == 0 && listAvailable
    if !wantsListOnly, !requestedMimes.isEmpty, !requestedMimes.contains(where: isTextLikeMime) {
        TerminalDebugLog.log(.input, "clipboard paste read unsupported mimes=\(requestedMimes)")
        return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
    }

    if wantsListOnly {
        let available = TerminalPasteboardContent.hasText() ? ["text/plain"] : []
        TerminalDebugLog.log(.input, "clipboard paste list available=\(available)")
        bridge.completeClipboardRequest(statePtr: statePtr, contents: [], available: available, confirmed: false)
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    // Text and file URLs only so OSC 52 reads never materialize files as a side effect.
    guard let string = TerminalPasteboardContent.text(), !string.isEmpty else {
        TerminalDebugLog.log(.input, "clipboard paste read empty")
        return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
    }

    let available = listAvailable ? ["text/plain"] : []
    TerminalDebugLog.log(
        .input,
        "clipboard paste read bytes=\(string.utf8.count) lines=\(TerminalInputText.lineCount(in: string))",
    )
    let content = TerminalClipboardContent(mime: "text/plain", data: Data(string.utf8))
    bridge.completeClipboardRequest(statePtr: statePtr, contents: [content], available: available, confirmed: false)
    TerminalDebugLog.log(.input, "clipboard paste complete")
    return GHOSTTY_CLIPBOARD_READ_STARTED
}

func terminalControllerConfirmReadClipboardCallback(
    userdata: UnsafeMutableRawPointer?,
    confirm: UnsafePointer<ghostty_clipboard_confirm_s>,
    statePtr: UnsafeMutableRawPointer,
    request: ghostty_clipboard_request_e,
) {
    guard let userdata else { return }

    let bridge = Unmanaged<TerminalCallbackBridge>.fromOpaque(userdata).takeUnretainedValue()

    // `confirm`'s buffers are borrowed only for this call; copy out before hopping threads.
    let raw = confirm.pointee
    let contents = copyClipboardContents(raw.contents, count: raw.contents_len)
    let available = copyMimeList(raw.available, count: raw.available_len)
    let text = firstTextRepresentation(in: contents) ?? ""

    // Deny unmodeled request kinds explicitly so the requesting program does not hang.
    guard let kind = TerminalClipboardRequestKind(request) else {
        TerminalDebugLog.log(.input, "clipboard confirm denied: unrecognized request kind=\(request.rawValue)")
        let stateAddress = UInt(bitPattern: statePtr)
        terminalRunOnMain {
            guard let surface = bridge.rawSurface,
                  let statePtr = UnsafeMutableRawPointer(bitPattern: stateAddress)
            else { return }
            ghostty_surface_deny_clipboard_request(surface, statePtr)
        }
        return
    }

    TerminalDebugLog.log(
        .input,
        "clipboard paste confirm request=\(request.rawValue) bytes=\(text.utf8.count) lines=\(TerminalInputText.lineCount(in: text))",
    )

    // Register synchronously before the main hop so a racing teardown can find and deny it.
    let token = bridge.registerPendingClipboardRequest(statePtr)
    terminalRunOnMain {
        bridge.handleClipboardConfirmation(contents: text, kind: kind) { allowed in
            token.resolve(allowed, contents: contents, available: available)
        }
    }
}

// MARK: - C interop helpers

@MainActor
private func setPasteboardString(_ payloads: [TerminalClipboardContent]) {
    #if canImport(UIKit)
        if let text = payloads.first(where: { isTextLikeMime($0.mime) }) {
            UIPasteboard.general.string = String(decoding: text.data, as: UTF8.self)
        }
    #elseif canImport(AppKit)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        for payload in payloads {
            if isTextLikeMime(payload.mime) {
                pasteboard.setString(String(decoding: payload.data, as: UTF8.self), forType: .string)
            } else {
                pasteboard.setData(payload.data, forType: NSPasteboard.PasteboardType(payload.mime))
            }
        }
    #endif
}

private func isTextLikeMime(_ mime: String) -> Bool {
    mime == "text/plain" || mime.hasPrefix("text/plain;")
}

private func firstTextRepresentation(in contents: [TerminalClipboardContent]) -> String? {
    guard let chosen = contents.first(where: { isTextLikeMime($0.mime) }) ?? contents.first else {
        return nil
    }
    return String(decoding: chosen.data, as: UTF8.self)
}

private func copyClipboardContents(
    _ ptr: UnsafePointer<ghostty_clipboard_content_s>?,
    count: Int,
) -> [TerminalClipboardContent] {
    guard let ptr, count > 0 else { return [] }
    return UnsafeBufferPointer(start: ptr, count: count).map { item in
        let mime = String(cString: item.mime)
        let data = item.len > 0 ? Data(bytes: UnsafeRawPointer(item.data), count: item.len) : Data()
        return TerminalClipboardContent(mime: mime, data: data)
    }
}

private func copyMimeList(
    _ ptr: UnsafePointer<UnsafePointer<CChar>>?,
    count: Int,
) -> [String] {
    guard let ptr, count > 0 else { return [] }
    return UnsafeBufferPointer(start: ptr, count: count).map { String(cString: $0) }
}

private func allocateCString(_ value: String) -> UnsafeMutablePointer<CChar> {
    let bytes = value.utf8CString
    let buffer = UnsafeMutableBufferPointer<CChar>.allocate(capacity: bytes.count)
    _ = buffer.initialize(from: bytes)
    return buffer.baseAddress!
}

/// Builds a `ghostty_clipboard_complete_s` over temporary caller-owned buffers for the duration of `body`.
func withClipboardCompletePayload<R>(
    contents: [TerminalClipboardContent],
    available: [String],
    confirmed: Bool,
    remember: Bool,
    _ body: (UnsafePointer<ghostty_clipboard_complete_s>) -> R,
) -> R {
    var mimeCStrings: [UnsafeMutablePointer<CChar>] = []
    var dataBuffers: [UnsafeMutableRawPointer] = []
    var availableCStrings: [UnsafeMutablePointer<CChar>] = []
    defer {
        mimeCStrings.forEach { $0.deallocate() }
        dataBuffers.forEach { $0.deallocate() }
        availableCStrings.forEach { $0.deallocate() }
    }

    let cContents: [ghostty_clipboard_content_s] = contents.map { content in
        let mimePtr = allocateCString(content.mime)
        mimeCStrings.append(mimePtr)
        let byteCount = content.data.count
        let dataPtr = UnsafeMutableRawPointer.allocate(
            byteCount: max(byteCount, 1),
            alignment: MemoryLayout<UInt8>.alignment,
        )
        if byteCount > 0 {
            content.data.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    dataPtr.copyMemory(from: base, byteCount: byteCount)
                }
            }
        }
        dataBuffers.append(dataPtr)
        return ghostty_clipboard_content_s(
            mime: UnsafePointer(mimePtr),
            data: dataPtr.assumingMemoryBound(to: CChar.self),
            len: byteCount,
        )
    }

    availableCStrings = available.map(allocateCString)
    let availablePtrs = availableCStrings.map { UnsafePointer($0) }

    return cContents.withUnsafeBufferPointer { contentsBuf in
        availablePtrs.withUnsafeBufferPointer { availableBuf in
            var complete = ghostty_clipboard_complete_s(
                contents: contentsBuf.baseAddress,
                contents_len: contentsBuf.count,
                available: availableBuf.baseAddress,
                available_len: availableBuf.count,
                confirmed: confirmed,
                remember: remember,
            )
            return withUnsafePointer(to: &complete) { body($0) }
        }
    }
}
