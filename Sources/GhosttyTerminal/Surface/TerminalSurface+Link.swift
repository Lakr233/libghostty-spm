//
//  TerminalSurface+Link.swift
//  libghostty-spm
//

import CoreGraphics
import GhosttyKit

/// A link supplied by terminal output. Validate its target before opening it.
public struct TerminalLink: Sendable {
    /// The OSC 8 destination or the text matched by a configured link rule.
    public let url: String
    /// `.osc8` for an explicit destination, `.unknown` for a text match.
    public let kind: TerminalOpenURLKind
}

public extension TerminalSurface {
    /// Reads the link under a point in top-left-origin surface points, using
    /// the same coordinate space as `sendMousePos`. This leaves the mouse,
    /// hover, and selection alone. It sends no input and opens no URL.
    ///
    /// OSC 8 targets take precedence over the visible label. When
    /// `link-osc8` is disabled, a hyperlinked cell returns nil. Plain text
    /// links use Ghostty's Command-click matcher, including soft wraps.
    /// Matched file paths are returned as terminal text. A text match
    /// without a separator before a hard right edge reads as nil.
    /// Lookup is independent of mouse reporting and link previews.
    /// Hosts decide whether to activate a link and validate its destination.
    ///
    /// Schedule this read with `DispatchQueue.main.async` from Ghostty's
    /// open URL, link hover, or mouse shape callbacks. Ghostty can hold the
    /// renderer lock while delivering those callbacks.
    ///
    /// Returns nil for a miss, a freed surface, or a prebuilt binary from
    /// before the lookup API was added.
    func readLink(at point: CGPoint) -> TerminalLink? {
        #if GHOSTTY_HAS_READ_LINK
            guard let surface = rawValue, point.x.isFinite, point.y.isFinite else { return nil }
            var kind = GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN
            let result = ghostty_surface_read_link(surface, Double(point.x), Double(point.y), &kind)
            defer { ghostty_string_free(result) }
            guard let ptr = result.ptr, result.len > 0 else { return nil }
            let bytes = UnsafeRawBufferPointer(start: ptr, count: Int(result.len))
            return TerminalLink(url: String(decoding: bytes, as: UTF8.self), kind: TerminalOpenURLKind(kind))
        #else
            return nil
        #endif
    }
}
