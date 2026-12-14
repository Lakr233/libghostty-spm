//
//  TerminalView.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import CoreGraphics
import Foundation
import GhosttyKit

#if canImport(UIKit)
    import UIKit

    public typealias TerminalView = UITerminalView
#elseif canImport(AppKit)
    import AppKit

    public typealias TerminalView = AppTerminalView
#endif

public extension TerminalView {
    // MARK: - Process

    /// PID of the pty's foreground process group (`tcgetpgrp(pty)`). When the
    /// user runs a program in the pty this is that program's pid, so hosts can
    /// correlate the surface with an external process list. Nil until the
    /// surface has a process.
    var foregroundPid: pid_t? {
        surface?.foregroundPid
    }

    /// Name of the pty's controlling tty (e.g. `/dev/ttys004`), or nil until
    /// the surface has a process.
    var ttyName: String? {
        surface?.ttyName
    }

    // MARK: - Layout & Appearance

    func fitToSize() {
        core.fitToSize()
    }

    /// The surface's font size in points, nil while there is no surface.
    /// Ghostty cannot report it, so the wrapper tracks every change it
    /// makes; ``TerminalSurfaceFontSizeDelegate`` hears each one.
    var fontSize: Float? {
        core.fontSize?.points
    }

    // MARK: - Input & Navigation

    /// ``sendKey(_:)`` for a key and its modifiers: `sendKey(.enter)`,
    /// `sendKey(.tab, modifiers: .shift)`.
    @discardableResult
    func sendKey(_ key: TerminalKey, modifiers: TerminalInputModifiers = []) -> Bool {
        sendKey(TerminalKeyPress(key, modifiers: modifiers))
    }

    /// Invoke a named Ghostty binding action (e.g. "copy_to_clipboard",
    /// "clear_screen"). Returns true when the action dispatched. The four
    /// font-size actions (`increase_font_size:N`, `decrease_font_size:N`,
    /// `set_font_size:N`, `reset_font_size`) move ``fontSize``.
    @discardableResult
    func performBindingAction(_ action: String) -> Bool {
        surface?.performBindingAction(action) ?? false
    }

    /// Jump the viewport by a number of shell prompts.
    ///
    /// Negative offsets move toward older prompts and positive offsets move
    /// toward newer prompts. Prompt navigation requires shell integration.
    @discardableResult
    func jumpToPrompt(by offset: Int16) -> Bool {
        surface?.jumpToPrompt(by: offset) ?? false
    }

    /// Reveal an absolute scrollback row, where zero is the first row.
    @discardableResult
    func scrollToRow(_ row: UInt) -> Bool {
        surface?.scrollToRow(row) ?? false
    }

    /// Whether the application currently owns the mouse.
    var isMouseCaptured: Bool {
        surface?.isMouseCaptured ?? false
    }

    /// View points. Ghostty applies content scale internally.
    func sendMousePos(
        x: Double,
        y: Double,
        modifiers: TerminalInputModifiers = [],
    ) {
        surface?.sendMousePos(x: x, y: y, modifiers: modifiers)
    }

    @discardableResult
    func sendMouseButton(
        state: ghostty_input_mouse_state_e,
        button: ghostty_input_mouse_button_e,
        modifiers: TerminalInputModifiers = [],
    ) -> Bool {
        surface?.sendMouseButton(
            state: state,
            button: button,
            modifiers: modifiers,
        ) ?? false
    }

    func sendMouseScroll(
        x: Double,
        y: Double,
        mods: TerminalScrollModifiers = TerminalScrollModifiers(precision: true),
    ) {
        surface?.sendMouseScroll(x: x, y: y, mods: mods)
    }

    // MARK: - Selection

    /// Where the selection lies on screen, nil when there is none or
    /// none of it is in view. See ``TerminalSurface/selectionRegion()``.
    var selectionRegion: TerminalSelectionRegion? {
        surface?.selectionRegion()
    }

    /// The viewport cell under `point`, in this view's coordinate system.
    func viewportCell(at point: CGPoint) -> TerminalViewportCell? {
        surface?.viewportCell(at: surfacePoint(point), scale: CGFloat(core.scaleFactor()))
    }

    /// Whether the cell under `point` (this view's coordinates) is selected.
    func selectionContains(_ point: CGPoint) -> Bool {
        surface?.selectionContains(surfacePoint(point), scale: CGFloat(core.scaleFactor())) ?? false
    }
}

extension TerminalView {
    func adoptColorScheme(_ scheme: TerminalColorScheme) {
        surface?.setColorScheme(scheme.ghosttyValue)
        if let controller,
           let viewState = delegate as? TerminalViewState,
           viewState.controller === controller
        {
            viewState.adoptSoon(terminalColorScheme: scheme)
        } else {
            controller?.setColorScheme(scheme)
        }
    }
}
