//
//  TerminalCallbackBridge.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import Foundation
import GhosttyKit

struct TerminalLinkProbe {
    var found = false
    var url: String?
    var opened = false
}

/// Dispatches Ghostty C runtime callbacks to a ``TerminalSurfaceViewDelegate``.
@MainActor
final class TerminalCallbackBridge {
    weak var delegate: (any TerminalSurfaceViewDelegate)?
    nonisolated(unsafe) var rawSurface: ghostty_surface_t?
    var scrollbar: TerminalScrollbar?
    var onScrollbarChange: (() -> Void)?
    var onCellSizeChange: ((UInt32, UInt32) -> Void)?
    var onRenderRequest: (() -> Void)?
    var onMouseShape: ((ghostty_action_mouse_shape_e) -> Void)?
    var onConfigChange: (() -> Void)?
    var linkProbe: TerminalLinkProbe?

    init(delegate: (any TerminalSurfaceViewDelegate)? = nil) {
        self.delegate = delegate
    }

    /// Hovers `x`, `y` (view points) and hands `body` the link Ghostty reports there, keeping what the pointer
    /// causes from the host. It starts off the view, so Ghostty sees a cell transition, and ends there.
    ///
    /// A mouse event that changes the modifiers makes Ghostty report the program's own shape (OSC 22), which can
    /// be the pointer a link has. They change off the view, before the probe counts; -2 because Ghostty ignores
    /// a move of less than a pixel.
    func probeLink<Result>(
        x: Double,
        y: Double,
        mods: TerminalInputModifiers,
        on surface: TerminalSurface,
        _ body: (TerminalLinkProbe) -> Result,
    ) -> Result {
        surface.sendMousePos(x: -1, y: -1, mods: GHOSTTY_MODS_NONE)
        linkProbe = TerminalLinkProbe()
        defer {
            surface.sendMousePos(x: -1, y: -1, mods: GHOSTTY_MODS_NONE)
            linkProbe = nil
        }
        surface.sendMousePos(x: -2, y: -2, modifiers: mods)
        linkProbe = TerminalLinkProbe()
        surface.sendMousePos(x: x, y: y, modifiers: mods)
        return body(linkProbe!)
    }

    @discardableResult
    func handleAction(_ action: ghostty_action_s) -> Bool {
        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            let title = String(cString: action.action.set_title.title)
            TerminalDebugLog.log(.actions, "callback action=set_title title=\(TerminalDebugLog.describe(title))")
            (delegate as? any TerminalSurfaceTitleDelegate)?.terminalDidChangeTitle(title)

        case GHOSTTY_ACTION_CELL_SIZE:
            let cellSize = action.action.cell_size
            TerminalDebugLog.log(.actions, "callback action=cell_size width=\(cellSize.width) height=\(cellSize.height)")
            onCellSizeChange?(cellSize.width, cellSize.height)

        case GHOSTTY_ACTION_RING_BELL:
            TerminalDebugLog.log(.actions, "callback action=ring_bell")
            (delegate as? any TerminalSurfaceBellDelegate)?.terminalDidRingBell()

        case GHOSTTY_ACTION_RENDER:
            TerminalDebugLog.log(.render, "callback action=render")
            onRenderRequest?()

        case GHOSTTY_ACTION_CONFIG_CHANGE:
            // Ghostty applies the new config internally without triggering a repaint.
            TerminalDebugLog.log(.actions, "callback action=config_change")
            onRenderRequest?()
            onConfigChange?()

        case GHOSTTY_ACTION_PROGRESS_REPORT:
            let report = action.action.progress_report
            let state = TerminalProgressState(report.state) ?? .set
            let percent: Int? = report.progress < 0 ? nil : Int(report.progress)
            TerminalDebugLog.log(
                .actions,
                "callback action=progress_report state=\(state) percent=\(percent.map { "\($0)" } ?? "nil")",
            )
            (delegate as? any TerminalSurfaceProgressReportDelegate)?
                .terminalDidReportProgress(state: state, percent: percent)

        case GHOSTTY_ACTION_COLOR_CHANGE:
            let payload = action.action.color_change
            let change = TerminalColorChange(
                kind: TerminalColorChangeKind(payload.kind),
                color: TerminalColor(red: payload.r, green: payload.g, blue: payload.b),
            )
            TerminalDebugLog.log(
                .actions,
                "callback action=color_change kind=\(change.kind) r=\(payload.r) g=\(payload.g) b=\(payload.b)",
            )
            (delegate as? any TerminalSurfaceColorChangeDelegate)?.terminalDidChangeColor(change)

        case GHOSTTY_ACTION_COMMAND_FINISHED:
            let finished = action.action.command_finished
            let exit: Int? = finished.exit_code < 0 ? nil : Int(finished.exit_code)
            TerminalDebugLog.log(
                .actions,
                "callback action=command_finished exit=\(exit.map { "\($0)" } ?? "nil") duration_ns=\(finished.duration)",
            )
            (delegate as? any TerminalSurfaceCommandFinishedDelegate)?
                .terminalDidFinishCommand(exitCode: exit, durationNanos: finished.duration)

        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            let payload = action.action.desktop_notification
            let title = String(cString: payload.title)
            let body = String(cString: payload.body)
            TerminalDebugLog.log(
                .actions,
                "callback action=desktop_notification title=\(TerminalDebugLog.describe(title)) body=\(TerminalDebugLog.describe(body))",
            )
            (delegate as? any TerminalSurfaceDesktopNotificationDelegate)?
                .terminalDidRequestDesktopNotification(title: title, body: body)

        case GHOSTTY_ACTION_OPEN_URL:
            // Core falls back to its own opener when false is returned.
            return handleOpenURL(action.action.open_url)

        case GHOSTTY_ACTION_MOUSE_SHAPE:
            let shape = action.action.mouse_shape
            if linkProbe != nil {
                if shape == GHOSTTY_MOUSE_SHAPE_POINTER {
                    linkProbe?.found = true
                }
                return false
            }
            TerminalDebugLog.log(.actions, "callback action=mouse_shape value=\(shape.rawValue)")
            onMouseShape?(shape)
            (delegate as? any TerminalSurfaceMouseShapeDelegate)?
                .terminalDidChangeMouseShape(TerminalMouseShape(shape))

        case GHOSTTY_ACTION_MOUSE_OVER_LINK:
            let payload = action.action.mouse_over_link
            let url = payload.len > 0 ? decodeUTF8(payload.url, length: Int(payload.len)) : nil
            if linkProbe != nil {
                linkProbe?.url = url
                return false
            }
            TerminalDebugLog.log(
                .actions,
                "callback action=mouse_over_link url=\(url.map { TerminalDebugLog.describe($0) } ?? "nil")",
            )
            (delegate as? any TerminalSurfaceHoverLinkDelegate)?.terminalDidUpdateHoverLink(url)

        case GHOSTTY_ACTION_PWD:
            let pwd = String(cString: action.action.pwd.pwd)
            TerminalDebugLog.log(.actions, "callback action=pwd pwd=\(TerminalDebugLog.describe(pwd))")
            (delegate as? any TerminalSurfacePwdDelegate)?.terminalDidChangeWorkingDirectory(pwd)

        case GHOSTTY_ACTION_SCROLLBAR:
            let payload = action.action.scrollbar
            let reported = TerminalScrollbar(total: payload.total, offset: payload.offset, len: payload.len)
            let changed = scrollbar != reported
            scrollbar = reported
            if changed {
                onScrollbarChange?()
            }
            TerminalDebugLog.log(
                .actions,
                "callback action=scrollbar total=\(payload.total) offset=\(payload.offset) len=\(payload.len)",
            )
            (delegate as? any TerminalSurfaceScrollbarDelegate)?.terminalDidUpdateScrollbar(reported)

        case GHOSTTY_ACTION_START_SEARCH:
            let needle = String(cString: action.action.start_search.needle)
            TerminalDebugLog.log(.actions, "callback action=start_search needle=\(TerminalDebugLog.describe(needle))")
            (delegate as? any TerminalSurfaceSearchDelegate)?
                .terminalDidStartSearch(needle: needle.isEmpty ? nil : needle)

        case GHOSTTY_ACTION_END_SEARCH:
            TerminalDebugLog.log(.actions, "callback action=end_search")
            (delegate as? any TerminalSurfaceSearchDelegate)?.terminalDidEndSearch()

        case GHOSTTY_ACTION_SEARCH_TOTAL:
            let total = action.action.search_total.total
            TerminalDebugLog.log(.actions, "callback action=search_total total=\(total)")
            (delegate as? any TerminalSurfaceSearchDelegate)?
                .terminalDidUpdateSearchTotal(total < 0 ? nil : Int(total))

        case GHOSTTY_ACTION_SEARCH_SELECTED:
            let selected = action.action.search_selected.selected
            TerminalDebugLog.log(.actions, "callback action=search_selected selected=\(selected)")
            (delegate as? any TerminalSurfaceSearchDelegate)?
                .terminalDidUpdateSearchSelected(selected < 0 ? nil : Int(selected))

        default:
            TerminalDebugLog.log(.actions, "callback action=\(TerminalDebugLog.describe(action.tag))")
        }
        return false
    }

    @discardableResult
    func handleOpenURL(_ payload: ghostty_action_open_url_s) -> Bool {
        let kind = TerminalOpenURLKind(payload.kind)
        let url = decodeUTF8(payload.url, length: Int(payload.len))
        TerminalDebugLog.log(.actions, "callback action=open_url kind=\(kind) url=\(TerminalDebugLog.describe(url))")
        let handled: Bool
        if let handler = delegate as? any TerminalSurfaceOpenURLHandlingDelegate {
            handled = handler.terminalShouldHandleOpenURL(url, kind: kind)
        } else if let observer = delegate as? any TerminalSurfaceOpenURLDelegate {
            observer.terminalDidRequestOpenURL(url, kind: kind)
            handled = true
        } else {
            handled = false
        }
        if handled {
            linkProbe?.opened = true
        }
        return handled
    }

    func handleClose(processAlive: Bool) {
        TerminalDebugLog.log(.lifecycle, "callback close processAlive=\(processAlive)")
        (delegate as? any TerminalSurfaceCloseDelegate)?.terminalDidClose(processAlive: processAlive)
    }

    func handleClipboardConfirmation(
        contents: String,
        kind: TerminalClipboardRequestKind,
        completion: @escaping (Bool) -> Void,
    ) {
        guard let delegate = delegate as? any TerminalSurfaceClipboardConfirmationDelegate else {
            completion(false)
            return
        }
        delegate.terminalDidRequestClipboardConfirmation(
            TerminalClipboardConfirmationRequest(contents: contents, kind: kind, completion: completion),
        )
    }

    // MARK: - Clipboard read confirmation bookkeeping

    // Guards `pendingClipboardRequests` so each libghostty `ClipboardRequest*` is
    // answered at most once, even when host UI resolution races surface teardown
    // (`denyAllPendingClipboardRequests` from `nonisolated deinit`). Held only
    // around set mutations, never across libghostty calls.
    private let pendingClipboardRequestsLock = NSLock()
    private nonisolated(unsafe) var pendingClipboardRequests: Set<UInt> = []

    nonisolated func registerPendingClipboardRequest(_ statePtr: UnsafeMutableRawPointer) -> PendingClipboardRequest {
        pendingClipboardRequestsLock.withLock {
            _ = pendingClipboardRequests.insert(UInt(bitPattern: statePtr))
        }
        return PendingClipboardRequest(statePtr: statePtr, bridge: self)
    }

    fileprivate nonisolated func takePendingClipboardRequest(_ statePtr: UnsafeMutableRawPointer) -> Bool {
        pendingClipboardRequestsLock.withLock {
            pendingClipboardRequests.remove(UInt(bitPattern: statePtr)) != nil
        }
    }

    /// Must run before clearing `rawSurface` or freeing the surface.
    nonisolated func denyAllPendingClipboardRequests() {
        let pending: [UInt] = pendingClipboardRequestsLock.withLock {
            guard !pendingClipboardRequests.isEmpty else { return [] }
            let addresses = Array(pendingClipboardRequests)
            pendingClipboardRequests.removeAll()
            return addresses
        }
        for address in pending {
            if let statePtr = UnsafeMutableRawPointer(bitPattern: address) {
                finishClipboardRequest(statePtr, allowed: false, contents: [], available: [])
            }
        }
    }

    nonisolated func completeClipboardRequest(
        statePtr: UnsafeMutableRawPointer,
        contents: [TerminalClipboardContent],
        available: [String],
        confirmed: Bool,
    ) {
        guard let surface = rawSurface else { return }
        withClipboardCompletePayload(
            contents: contents,
            available: available,
            confirmed: confirmed,
            remember: false,
        ) { complete in
            ghostty_surface_complete_clipboard_request(surface, complete, statePtr)
        }
    }

    #if DEBUG
        private nonisolated(unsafe) var _testHooks_clipboardAnswerCount = 0
        var testHooks_clipboardAnswerCount: Int {
            pendingClipboardRequestsLock.withLock { _testHooks_clipboardAnswerCount }
        }
    #endif

    fileprivate nonisolated func finishClipboardRequest(
        _ statePtr: UnsafeMutableRawPointer,
        allowed: Bool,
        contents: [TerminalClipboardContent],
        available: [String],
    ) {
        #if DEBUG
            pendingClipboardRequestsLock.withLock { _testHooks_clipboardAnswerCount += 1 }
        #endif

        guard let surface = rawSurface else {
            TerminalDebugLog.log(.input, "clipboard confirm resolve skipped: missing surface")
            return
        }

        guard allowed else {
            ghostty_surface_deny_clipboard_request(surface, statePtr)
            TerminalDebugLog.log(.input, "clipboard confirm denied")
            return
        }

        completeClipboardRequest(
            statePtr: statePtr,
            contents: contents,
            available: available,
            confirmed: true,
        )
        TerminalDebugLog.log(.input, "clipboard confirm allowed")
    }
}

struct PendingClipboardRequest: @unchecked Sendable {
    private let statePtr: UnsafeMutableRawPointer
    private weak var bridge: TerminalCallbackBridge?

    fileprivate init(statePtr: UnsafeMutableRawPointer, bridge: TerminalCallbackBridge) {
        self.statePtr = statePtr
        self.bridge = bridge
    }

    func resolve(_ allowed: Bool, contents: [TerminalClipboardContent], available: [String]) {
        guard let bridge, bridge.takePendingClipboardRequest(statePtr) else { return }
        bridge.finishClipboardRequest(statePtr, allowed: allowed, contents: contents, available: available)
    }
}

private func decodeUTF8(_ pointer: UnsafePointer<CChar>, length: Int) -> String {
    guard length > 0 else { return "" }
    return String(decoding: UnsafeRawBufferPointer(start: pointer, count: length), as: UTF8.self)
}
