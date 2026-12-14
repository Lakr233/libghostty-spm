//
//  TerminalSurfaceViewDelegate.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import Foundation
import GhosttyKit

@MainActor
public protocol TerminalSurfaceViewDelegate: AnyObject {}

@MainActor
public protocol TerminalSurfaceTitleDelegate: TerminalSurfaceViewDelegate {
    func terminalDidChangeTitle(_ title: String)
}

@MainActor
public protocol TerminalSurfaceGridResizeDelegate: TerminalSurfaceViewDelegate {
    func terminalDidResize(_ size: TerminalGridMetrics)
}

@MainActor
public protocol TerminalSurfaceResizeDelegate: TerminalSurfaceViewDelegate {
    func terminalDidResize(columns: Int, rows: Int)
}

@MainActor
public protocol TerminalSurfaceFocusDelegate: TerminalSurfaceViewDelegate {
    func terminalDidChangeFocus(_ focused: Bool)
}

@MainActor
public protocol TerminalSurfaceBellDelegate: TerminalSurfaceViewDelegate {
    func terminalDidRingBell()
}

/// One report from Ghostty's scrollback search, forwarded by ``TerminalViewState/onSearch``.
public enum TerminalSearchEvent: Equatable, Sendable {
    /// A binding requested search UI (`start_search`, `search_selection`) with an optional initial needle.
    case started(needle: String?)
    /// The `end_search` binding ran.
    case ended
    /// Total matches found so far, or nil while unknown.
    case total(Int?)
    /// Index of the selected match, or nil when none is selected.
    case selected(Int?)
}

/// Scrollback search callbacks for `start_search`, `search:<needle>`, `navigate_search`, and `end_search`.
@MainActor
public protocol TerminalSurfaceSearchDelegate: TerminalSurfaceViewDelegate {
    func terminalDidStartSearch(needle: String?)
    func terminalDidEndSearch()
    func terminalDidUpdateSearchTotal(_ total: Int?)
    func terminalDidUpdateSearchSelected(_ selected: Int?)
}

@MainActor
public protocol TerminalSurfaceCloseDelegate: TerminalSurfaceViewDelegate {
    func terminalDidClose(processAlive: Bool)
}

/// The operation that caused Ghostty to request a clipboard decision.
public enum TerminalClipboardRequestKind: Sendable {
    case paste, osc52Read, osc52Write

    init?(_ rawValue: ghostty_clipboard_request_e) {
        switch rawValue {
        case GHOSTTY_CLIPBOARD_REQUEST_PASTE: self = .paste
        case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ: self = .osc52Read
        case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE: self = .osc52Write
        default: return nil
        }
    }
}

/// One-shot host decision for a protected clipboard request. Call ``respond(allow:)`` once;
/// dropping an unanswered request denies it.
@MainActor
public final class TerminalClipboardConfirmationRequest {
    public let contents: String
    public let kind: TerminalClipboardRequestKind

    private var completion: ((Bool) -> Void)?

    init(contents: String, kind: TerminalClipboardRequestKind, completion: @escaping (Bool) -> Void) {
        self.contents = contents
        self.kind = kind
        self.completion = completion
    }

    public func respond(allow: Bool) {
        guard let completion else { return }
        self.completion = nil
        completion(allow)
    }

    deinit {
        MainActor.assumeIsolated {
            completion?(false)
        }
    }
}

/// Host confirmation UI for unsafe paste and protected OSC 52 operations; denied if unimplemented.
@MainActor
public protocol TerminalSurfaceClipboardConfirmationDelegate: TerminalSurfaceViewDelegate {
    func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest)
}

// MARK: - Extended action delegates

/// State of an OSC 9;4 / DECSET progress report.
public enum TerminalProgressState: Sendable {
    case remove, set, error, indeterminate, pause

    init?(_ raw: ghostty_action_progress_report_state_e) {
        switch raw {
        case GHOSTTY_PROGRESS_STATE_REMOVE: self = .remove
        case GHOSTTY_PROGRESS_STATE_SET: self = .set
        case GHOSTTY_PROGRESS_STATE_ERROR: self = .error
        case GHOSTTY_PROGRESS_STATE_INDETERMINATE: self = .indeterminate
        case GHOSTTY_PROGRESS_STATE_PAUSE: self = .pause
        default: return nil
        }
    }
}

/// OSC 9;4 progress report (`percent` is 0–100, or nil when omitted).
@MainActor
public protocol TerminalSurfaceProgressReportDelegate: TerminalSurfaceViewDelegate {
    func terminalDidReportProgress(state: TerminalProgressState, percent: Int?)
}

public enum TerminalColorChangeKind: Hashable, Sendable {
    case foreground, background, cursor
    case palette(Int)

    init(_ raw: ghostty_action_color_kind_e) {
        switch raw {
        case GHOSTTY_ACTION_COLOR_KIND_FOREGROUND: self = .foreground
        case GHOSTTY_ACTION_COLOR_KIND_BACKGROUND: self = .background
        case GHOSTTY_ACTION_COLOR_KIND_CURSOR: self = .cursor
        default: self = .palette(Int(raw.rawValue))
        }
    }
}

public struct TerminalColorChange: Hashable, Sendable {
    public let kind: TerminalColorChangeKind
    public let color: TerminalColor

    public init(kind: TerminalColorChangeKind, color: TerminalColor) {
        self.kind = kind
        self.color = color
    }
}

/// OSC 10/11/12 and OSC 4 color updates (resets arrive as the config's color).
@MainActor
public protocol TerminalSurfaceColorChangeDelegate: TerminalSurfaceViewDelegate {
    func terminalDidChangeColor(_ change: TerminalColorChange)
}

/// Shell-integration command exit (`exitCode` is nil if unreported; `durationNanos` is wall-clock ns).
@MainActor
public protocol TerminalSurfaceCommandFinishedDelegate: TerminalSurfaceViewDelegate {
    func terminalDidFinishCommand(exitCode: Int?, durationNanos: UInt64)
}

/// OSC 9 / OSC 777 desktop notification.
@MainActor
public protocol TerminalSurfaceDesktopNotificationDelegate: TerminalSurfaceViewDelegate {
    func terminalDidRequestDesktopNotification(title: String, body: String)
}

public enum TerminalOpenURLKind: Sendable {
    case unknown, text, html, osc8

    init(_ raw: ghostty_action_open_url_kind_e) {
        switch raw {
        case GHOSTTY_ACTION_OPEN_URL_KIND_TEXT: self = .text
        case GHOSTTY_ACTION_OPEN_URL_KIND_HTML: self = .html
        case GHOSTTY_ACTION_OPEN_URL_KIND_OSC8: self = .osc8
        default: self = .unknown
        }
    }
}

/// User activated a hyperlink; adopting this takes every link.
/// Use ``TerminalSurfaceOpenURLHandlingDelegate`` to decide per link.
@MainActor
public protocol TerminalSurfaceOpenURLDelegate: TerminalSurfaceViewDelegate {
    func terminalDidRequestOpenURL(_ url: String, kind: TerminalOpenURLKind)
}

/// User activated a hyperlink and the delegate decides whether to handle it.
/// Return `true` if handled, or `false` to defer to Ghostty (which only opens `.text`/`.html` on macOS and nothing on iOS).
/// Takes precedence over ``TerminalSurfaceOpenURLDelegate`` when both are adopted.
@MainActor
public protocol TerminalSurfaceOpenURLHandlingDelegate: TerminalSurfaceViewDelegate {
    func terminalShouldHandleOpenURL(_ url: String, kind: TerminalOpenURLKind) -> Bool
}

/// Mouse hovered over a recognized hyperlink (`nil` when hover ends).
@MainActor
public protocol TerminalSurfaceHoverLinkDelegate: TerminalSurfaceViewDelegate {
    func terminalDidUpdateHoverLink(_ url: String?)
}

/// Ghostty mouse cursor shape (OSC 22 / application request).
public enum TerminalMouseShape: Sendable, Equatable {
    case `default`, pointer, text, notAllowed, other

    init(_ raw: ghostty_action_mouse_shape_e) {
        switch raw {
        case GHOSTTY_MOUSE_SHAPE_DEFAULT: self = .default
        case GHOSTTY_MOUSE_SHAPE_POINTER: self = .pointer
        case GHOSTTY_MOUSE_SHAPE_TEXT, GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT, GHOSTTY_MOUSE_SHAPE_CELL: self = .text
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP: self = .notAllowed
        default: self = .other
        }
    }
}

@MainActor
public protocol TerminalSurfaceMouseShapeDelegate: TerminalSurfaceViewDelegate {
    func terminalDidChangeMouseShape(_ shape: TerminalMouseShape)
}

/// OSC 7 working-directory update.
@MainActor
public protocol TerminalSurfacePwdDelegate: TerminalSurfaceViewDelegate {
    func terminalDidChangeWorkingDirectory(_ path: String)
}

/// Scrollbar geometry in rows (`offset` rows scrolled above, `len` visible, `total` rows overall).
public struct TerminalScrollbar: Equatable, Sendable {
    public let total: UInt64
    public let offset: UInt64
    public let len: UInt64

    public init(total: UInt64, offset: UInt64, len: UInt64) {
        self.total = total
        self.offset = offset
        self.len = len
    }
}

@MainActor
public protocol TerminalSurfaceScrollbarDelegate: TerminalSurfaceViewDelegate {
    func terminalDidUpdateScrollbar(_ scrollbar: TerminalScrollbar)
}

/// Surface font size changed in points (pinch, Cmd+=/-/0, binding action, config reload, or new surface).
/// Feed persisted zoom into the *next* surface's ``TerminalSurfaceOptions/fontSize`` rather than mutating the live one.
@MainActor
public protocol TerminalSurfaceFontSizeDelegate: TerminalSurfaceViewDelegate {
    func terminalDidChangeFontSize(_ fontSize: Float)
}

/// Notifies when the underlying ``TerminalSurface`` is attached or detached.
@MainActor
public protocol TerminalSurfaceLifecycleDelegate: TerminalSurfaceViewDelegate {
    func terminalDidAttachSurface(_ surface: TerminalSurface)
    func terminalDidDetachSurface()
}

// MARK: - Clipboard content

/// Binary-safe MIME-typed clipboard representation.
public struct TerminalClipboardContent: Sendable {
    public let mime: String
    public let data: Data

    public init(mime: String, data: Data) {
        self.mime = mime
        self.data = data
    }
}
