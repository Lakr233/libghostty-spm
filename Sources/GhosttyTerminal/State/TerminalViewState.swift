//
//  TerminalViewState.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import Combine
import Foundation
import GhosttyKit
import SwiftUI

@MainActor
public final class TerminalViewState: ObservableObject {
    @Published public internal(set) var title: String = ""
    @Published public internal(set) var surfaceSize: TerminalGridMetrics?
    @Published public internal(set) var isFocused: Bool = false

    @Published public internal(set) var bellCount: Int = 0
    @Published public internal(set) var lastBellAt: Date?

    @Published public internal(set) var lastDesktopNotificationTitle: String?
    @Published public internal(set) var lastDesktopNotificationBody: String?
    @Published public internal(set) var lastDesktopNotificationAt: Date?

    @Published public internal(set) var workingDirectory: String?

    @Published public internal(set) var lastCommandExitCode: Int?
    @Published public internal(set) var lastCommandDurationNanos: UInt64?

    /// Latest scrollbar geometry reported by the terminal (nil until the first update).
    @Published public internal(set) var scrollbar: TerminalScrollbar?

    /// The attached surface's font size in points (nil until a surface is built).
    /// Pass this to the next surface's ``TerminalSurfaceOptions/fontSize`` rather
    /// than mutating `configuration`, which rebuilds the live surface.
    @Published public internal(set) var fontSize: Float?

    /// The effective config's `background`, or the color a program set with OSC 11.
    @Published public internal(set) var backgroundColor: TerminalColor
    var programBackgroundColor: TerminalColor?

    public internal(set) weak var surface: TerminalSurface?

    /// The platform view currently presenting this state (`nil` while detached;
    /// weak because the state outlives detached views).
    public var attachedPlatformView: TerminalView? { attachedView }
    weak var attachedView: TerminalView?

    /// Optional factory for a custom `TerminalView` subclass; read once when the
    /// SwiftUI representable creates the view.
    public var makePlatformView: (@MainActor () -> TerminalView)?
    private var pendingFocusRequest = false
    var pendingPublishes = TerminalPendingPublishes()

    /// Whether the attached surface keeps drawing; set false for mounted hidden
    /// tabs so only rendering stops and the display link is released.
    @Published public var isSurfaceVisible: Bool = true

    @Published public var configuration: TerminalSurfaceOptions = .init()
    public var onClose: ((Bool) -> Void)?
    @Published public internal(set) var controller: TerminalController

    #if canImport(UIKit)
        #if !targetEnvironment(macCatalyst)
            /// Items of the software keyboard's input accessory bar, in order.
            /// `nil` shows `TerminalInputAccessoryItem.defaultItems`; empty hides it.
            @Published public var inputAccessoryItems: [TerminalInputAccessoryItem]?
        #endif
    #endif

    /// Host hook for clipboard decisions (`clipboard-read/write = ask` or flagged
    /// unsafe paste). Answer via ``TerminalClipboardConfirmationRequest/respond(allow:)``.
    /// When `nil`, program reads/writes are denied and user pastes are allowed.
    public var onClipboardConfirmationRequest: ((TerminalClipboardConfirmationRequest) -> Void)?

    /// Host hook for the hovered link URL (or `nil` on leave). Called synchronously
    /// while Ghostty works on the surface; defer any surface readback to the next turn.
    public var onHoverLink: ((String?) -> Void)?

    /// Host hook for an activated link (cmd-click). Return `true` when handled,
    /// `false` to fall back to Ghostty's opener.
    public var onOpenURL: ((_ url: String, _ kind: TerminalOpenURLKind) -> Bool)?

    /// Host hook for Ghostty's scrollback search events, delivered in order and
    /// never coalesced.
    public var onSearch: ((TerminalSearchEvent) -> Void)?

    /// Hands keyboard focus to the attached terminal view imperatively; replays on
    /// window attach if called before the view is in a window.
    public func requestFocus() {
        pendingFocusRequest = true
        // Hop the runloop so SwiftUI `onChange` callers do not mutate focus mid-update.
        DispatchQueue.main.async { [weak self] in
            self?.replayPendingFocusIfNeeded()
        }
    }

    func replayPendingFocusIfNeeded() {
        guard pendingFocusRequest, let view = attachedView, view.acquireProgrammaticFocus() else {
            return
        }
        pendingFocusRequest = false
    }

    /// Pastes text into the attached surface (bracketed paste text path).
    @discardableResult
    public func paste(text: String) -> Bool {
        withSurface("paste") { $0.paste(text: text) }
    }

    /// Pastes text through paste protection — see ``TerminalSurface/pasteWithProtection(text:)``.
    @discardableResult
    public func pasteWithProtection(text: String) -> Bool {
        withSurface("protected paste") { $0.pasteWithProtection(text: text) }
    }

    /// Presses and releases a key on the attached surface — see ``TerminalSurface/sendKey(_:)``.
    @discardableResult
    public func sendKey(_ press: TerminalKeyPress) -> Bool {
        withSurface("key") { $0.sendKey(press) }
    }

    /// ``sendKey(_:)`` for a key and its modifiers.
    @discardableResult
    public func sendKey(_ key: TerminalKey, modifiers: TerminalInputModifiers = []) -> Bool {
        sendKey(TerminalKeyPress(key, modifiers: modifiers))
    }

    /// Invoke a named Ghostty binding action on the attached surface.
    @discardableResult
    public func performBindingAction(_ action: String) -> Bool {
        surface?.performBindingAction(action) ?? false
    }

    /// Jump the viewport by a number of shell prompts (negative = older, positive = newer).
    @discardableResult
    public func jumpToPrompt(by offset: Int16) -> Bool {
        surface?.jumpToPrompt(by: offset) ?? false
    }

    /// Reveal an absolute scrollback row, where zero is the first row.
    @discardableResult
    public func scrollToRow(_ row: UInt) -> Bool {
        surface?.scrollToRow(row) ?? false
    }

    /// Whether the application currently owns the mouse (DEC 1000/1002/1003).
    public var isMouseCaptured: Bool { surface?.isMouseCaptured ?? false }

    /// Where the selection lies on screen, or `nil` when none is in view.
    public var selectionRegion: TerminalSelectionRegion? { surface?.selectionRegion() }

    public func sendMousePos(x: Double, y: Double, modifiers: TerminalInputModifiers = []) {
        surface?.sendMousePos(x: x, y: y, modifiers: modifiers)
    }

    @discardableResult
    public func sendMouseButton(
        state: ghostty_input_mouse_state_e,
        button: ghostty_input_mouse_button_e,
        modifiers: TerminalInputModifiers = [],
    ) -> Bool {
        surface?.sendMouseButton(state: state, button: button, modifiers: modifiers) ?? false
    }

    public func sendMouseScroll(
        x: Double,
        y: Double,
        mods: TerminalScrollModifiers = TerminalScrollModifiers(precision: true),
    ) {
        surface?.sendMouseScroll(x: x, y: y, mods: mods)
    }

    public convenience init() {
        self.init(configSource: .none)
    }

    public convenience init(configFilePath: String?) {
        self.init(configSource: configFilePath.map(TerminalController.ConfigSource.file) ?? .none)
    }

    public convenience init(
        configSource: TerminalController.ConfigSource = .none,
        theme: TerminalTheme = .default,
        terminalConfiguration: TerminalConfiguration = .init(),
    ) {
        self.init(controller: TerminalController(
            configSource: configSource,
            theme: theme,
            terminalConfiguration: terminalConfiguration,
        ))
    }

    public init(controller: TerminalController) {
        self.controller = controller
        backgroundColor = controller.backgroundColor
        controller.addConfigObserver(ObjectIdentifier(self)) { [weak self] in
            self?.publishSoon(.config) { $0.publishBackgroundColor() }
        }
    }

    isolated deinit {
        controller.removeConfigObserver(ObjectIdentifier(self))
    }

    // MARK: - Forwarded from Controller

    public var renderedConfig: String { controller.renderedConfig }
    public var effectiveColorScheme: TerminalColorScheme { controller.effectiveColorScheme }
    public var theme: TerminalTheme { controller.theme }
    public var terminalConfiguration: TerminalConfiguration { controller.terminalConfiguration }

    // MARK: - Mutations

    public func adopt(colorScheme: ColorScheme) {
        adopt(terminalColorScheme: TerminalColorScheme(colorScheme))
    }

    public func adopt(terminalColorScheme colorScheme: TerminalColorScheme) {
        guard colorScheme != controller.effectiveColorScheme else { return }
        _ = applyControllerMutation { controller.setColorScheme(colorScheme, willChange: $0) }
    }

    @discardableResult
    public func setTheme(_ theme: TerminalTheme) -> Bool {
        applyControllerMutation { controller.setTheme(theme, willChange: $0) }
    }

    @discardableResult
    public func setTerminalConfiguration(_ terminalConfiguration: TerminalConfiguration) -> Bool {
        applyControllerMutation { controller.setTerminalConfiguration(terminalConfiguration, willChange: $0) }
    }

    func publishBackgroundColor() {
        let color = programBackgroundColor ?? controller.backgroundColor
        guard backgroundColor != color else { return }
        backgroundColor = color
    }

    private func withSurface(_ label: String, _ action: (TerminalSurface) -> Bool) -> Bool {
        guard let surface else {
            TerminalDebugLog.log(.input, "view state \(label) ignored: missing surface")
            return false
        }
        return action(surface)
    }

    private func applyControllerMutation(_ mutate: (@escaping () -> Void) -> Bool) -> Bool {
        let changed = mutate { self.objectWillChange.send() }
        publishBackgroundColor()
        return changed
    }
}
