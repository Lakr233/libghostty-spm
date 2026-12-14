//
//  TerminalSurfaceOptions.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import GhosttyKit

/// Where a precision scroll (trackpad, Magic Mouse, touch) leaves the viewport.
public enum TerminalScrollBehavior: Sendable {
    /// Moves by the pixel and settles onto a whole row once scrolling stops.
    case settlesOnRow
    /// Moves by the pixel and rests anywhere, aligning to a row only before row-based interactions.
    case restsAnywhere
    /// Moves a whole row at a time without smooth scrolling.
    case rowAtATime
}

public enum TerminalSurfaceContext: Sendable, Equatable {
    case window, split

    var ghosttyValue: ghostty_surface_context_e {
        switch self {
        case .window: GHOSTTY_SURFACE_CONTEXT_WINDOW
        case .split: GHOSTTY_SURFACE_CONTEXT_SPLIT
        }
    }
}

public struct TerminalSurfaceOptions: Sendable {
    public var backend: TerminalSessionBackend
    /// Initial font size in points overriding config `font-size`. Persists across config reloads
    /// until `reset_font_size`; changing it rebuilds the surface.
    public var fontSize: Float?
    public var workingDirectory: String?
    /// Extra environment variables passed to the spawned child process (exec backend).
    public var envVars: [String: String]
    /// Command overriding the default shell (exec backend). `nil` keeps the app config default.
    public var command: String?
    /// Whether the surface stays open after `command` exits. `nil` keeps the app config default.
    public var waitAfterCommand: Bool?
    public var context: TerminalSurfaceContext
    /// Coalescing window (ms) for host-driven resizes (`0` disables throttling).
    /// Leading + trailing throttle helps full-repaint TUIs settle during live drags.
    public var resizeThrottleMilliseconds: Double
    /// Applied to a live surface as it changes; not part of its identity.
    public var scrollBehavior: TerminalScrollBehavior

    public init(
        backend: TerminalSessionBackend = .exec,
        fontSize: Float? = nil,
        workingDirectory: String? = nil,
        envVars: [String: String] = [:],
        command: String? = nil,
        waitAfterCommand: Bool? = nil,
        context: TerminalSurfaceContext = .window,
        resizeThrottleMilliseconds: Double = 0,
        scrollBehavior: TerminalScrollBehavior = .settlesOnRow,
    ) {
        self.backend = backend
        self.fontSize = fontSize
        self.workingDirectory = workingDirectory
        self.envVars = envVars
        self.command = command
        self.waitAfterCommand = waitAfterCommand
        self.context = context
        self.resizeThrottleMilliseconds = max(0, resizeThrottleMilliseconds)
        self.scrollBehavior = scrollBehavior
    }

    /// Excludes `resizeThrottleMilliseconds` and `scrollBehavior`: both are live policies, not surface identity.
    func isEquivalent(to other: TerminalSurfaceOptions) -> Bool {
        fontSize == other.fontSize
            && workingDirectory == other.workingDirectory
            && envVars == other.envVars
            && command == other.command
            && waitAfterCommand == other.waitAfterCommand
            && context == other.context
            && backend.isEquivalent(to: other.backend)
    }

    var inMemorySession: InMemoryTerminalSession? {
        guard case let .inMemory(session) = backend else { return nil }
        return session
    }
}
