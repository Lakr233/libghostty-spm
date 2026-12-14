//
//  TerminalSurface.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import CoreGraphics
import Foundation
import GhosttyKit

/// Main-actor wrapper around `ghostty_surface_t`. Call ``free()`` explicitly
/// before deallocation (`deinit` cannot touch `@MainActor` state in Swift 6).
@MainActor
public final class TerminalSurface {
    private var surface: ghostty_surface_t?
    /// Notified on every font-size action (keybind, pinch, or binding action) because Ghostty has no font-size getter.
    var onFontSizeAction: ((TerminalFontSizeAction) -> Void)?
    /// Notified on every precision scroll (`y` positive toward scrollback) so the view can settle between-row offsets.
    var onPrecisionScroll: ((Double) -> Void)?

    init(_ surface: ghostty_surface_t) {
        self.surface = surface
    }

    var rawValue: ghostty_surface_t? { surface }

    // MARK: - Input

    @discardableResult
    func sendKeyEvent(_ event: ghostty_input_key_s) -> Bool {
        guard let s = surface else {
            TerminalDebugLog.log(.input, "surface key ignored: missing surface")
            return false
        }
        // Check binding state before sending the key, which can advance keybind state.
        let fontSizeAction = fontSizeAction(forKey: event)
        let result = ghostty_surface_key(s, event)
        let textDesc = event.text.map { TerminalDebugLog.describe(String(cString: $0)) } ?? "nil"
        TerminalDebugLog.log(.input, "surface key action=\(TerminalDebugLog.describe(event.action)) keycode=\(event.keycode) mods=0x\(String(event.mods.rawValue, radix: 16)) consumed=0x\(String(event.consumed_mods.rawValue, radix: 16)) text=\(textDesc) composing=\(event.composing) result=\(result)")
        if result, let fontSizeAction {
            onFontSizeAction?(fontSizeAction)
        }
        return result
    }

    /// Pastes text into the surface (framed in bracketed-paste markers when enabled).
    /// Keystrokes belong in ``sendKey(_:)``.
    @discardableResult
    public func paste(text: String) -> Bool {
        withSurfaceCString(text, label: "text") { ghostty_surface_text($0, $1, $2) }
    }

    /// Pastes text through Ghostty's paste protection; unsafe payloads reach the host as a
    /// ``TerminalClipboardConfirmationRequest`` instead of landing directly.
    @discardableResult
    public func pasteWithProtection(text: String) -> Bool {
        withSurfaceCString(text, label: "protected paste text") { ghostty_surface_paste_text($0, $1, $2) }
    }

    @discardableResult
    public func sendMouseButton(
        state: ghostty_input_mouse_state_e,
        button: ghostty_input_mouse_button_e,
        modifiers: TerminalInputModifiers = [],
    ) -> Bool {
        sendMouseButton(state: state, button: button, mods: modifiers.ghosttyMods)
    }

    @discardableResult
    public func sendMouseButton(
        state: ghostty_input_mouse_state_e,
        button: ghostty_input_mouse_button_e,
        mods: ghostty_input_mods_e,
    ) -> Bool {
        guard let s = surface else {
            TerminalDebugLog.log(.input, "surface mouse button ignored: missing surface")
            return false
        }
        let result = ghostty_surface_mouse_button(s, state, button, mods)
        TerminalDebugLog.log(.input, "surface mouseButton state=\(TerminalDebugLog.describe(state)) button=\(button.rawValue) mods=0x\(String(mods.rawValue, radix: 16)) result=\(result)")
        return result
    }

    public func sendMousePos(
        x: Double,
        y: Double,
        modifiers: TerminalInputModifiers = [],
    ) {
        sendMousePos(x: x, y: y, mods: modifiers.ghosttyMods)
    }

    public func sendMousePos(x: Double, y: Double, mods: ghostty_input_mods_e) {
        guard let s = surface else {
            TerminalDebugLog.log(.input, "surface mouse position ignored: missing surface")
            return
        }
        TerminalDebugLog.log(.input, "surface mousePos x=\(String(format: "%.2f", x)) y=\(String(format: "%.2f", y)) mods=0x\(String(mods.rawValue, radix: 16))")
        ghostty_surface_mouse_pos(s, x, y, mods)
    }

    public func sendMouseScroll(
        x: Double,
        y: Double,
        mods: TerminalScrollModifiers = TerminalScrollModifiers(precision: true),
    ) {
        guard let s = surface else {
            TerminalDebugLog.log(.input, "surface scroll ignored: missing surface")
            return
        }
        TerminalDebugLog.log(.input, "surface scroll x=\(String(format: "%.2f", x)) y=\(String(format: "%.2f", y)) mods=0x\(String(mods.rawValue, radix: 16))")
        ghostty_surface_mouse_scroll(s, x, y, mods.rawValue)
        if mods.precision, y != 0 {
            onPrecisionScroll?(y)
        }
    }

    func sendMouseScroll(x: Double, y: Double, mods: ghostty_input_scroll_mods_t) {
        sendMouseScroll(x: x, y: y, mods: TerminalScrollModifiers(rawValue: mods))
    }

    /// Whether the application currently owns the mouse (DEC 1000/1002/1003).
    public var isMouseCaptured: Bool {
        guard let s = surface else { return false }
        return ghostty_surface_mouse_captured(s)
    }

    func preedit(_ text: String) {
        _ = withSurfaceCString(text, category: .ime, label: "preedit") { ghostty_surface_preedit($0, $1, $2) }
    }

    private func withSurfaceCString(
        _ text: String,
        category: TerminalDebugCategory = .input,
        label: String,
        _ body: (ghostty_surface_t, UnsafePointer<CChar>, UInt) -> Void,
    ) -> Bool {
        guard let s = surface else {
            TerminalDebugLog.log(category, "surface \(label) ignored: missing surface")
            return false
        }
        TerminalDebugLog.log(category, "surface \(label)=\(TerminalDebugLog.describe(text))")
        text.withCString { body(s, $0, UInt(text.utf8.count)) }
        return true
    }

    // MARK: - Actions

    /// Invoke a named Ghostty binding action (same syntax as `keybind`, e.g. `copy_to_clipboard`).
    @discardableResult
    public func performBindingAction(_ action: String) -> Bool {
        guard let s = surface else {
            TerminalDebugLog.log(.actions, "binding action ignored: missing surface")
            return false
        }
        let result = action.withCString { ghostty_surface_binding_action(s, $0, UInt(action.utf8.count)) }
        TerminalDebugLog.log(.actions, "binding action=\(TerminalDebugLog.describe(action)) result=\(result)")
        if result, let fontSizeAction = TerminalFontSizeAction(bindingAction: action) {
            onFontSizeAction?(fontSizeAction)
        }
        return result
    }

    /// Jump the viewport by a number of shell prompts (negative toward older prompts).
    @discardableResult
    public func jumpToPrompt(by offset: Int16) -> Bool {
        performBindingAction("jump_to_prompt:\(offset)")
    }

    /// Reveal an absolute scrollback row, where zero is the first row.
    @discardableResult
    public func scrollToRow(_ row: UInt) -> Bool {
        performBindingAction("scroll_to_row:\(row)")
    }

    /// Resolves default Cmd+=/-/0 font-size bindings only when Ghostty confirms the key is bound
    /// (so kitty-encoded unbound Cmd chords or custom unmapped configs leave the tracked size alone).
    func fontSizeAction(forKey event: ghostty_input_key_s) -> TerminalFontSizeAction? {
        guard event.action == GHOSTTY_ACTION_PRESS || event.action == GHOSTTY_ACTION_REPEAT,
              !TerminalInputModifiers(rawValue: event.mods.rawValue).isDisjoint(with: [.super_, .superRight])
        else { return nil }
        let text = event.text.map { String(cString: $0) }
        let unshifted = Unicode.Scalar(event.unshifted_codepoint).map { String($0) }
        guard let action = TerminalFontSizeAction(commandKeyCharacters: [text, unshifted]),
              let s = surface
        else { return nil }
        var flags = ghostty_binding_flags_e(rawValue: 0)
        guard ghostty_surface_key_is_binding(s, event, &flags) else { return nil }
        return action
    }

    // MARK: - Rendering & Metrics

    func draw() {
        guard let s = surface else { return }
        TerminalDebugLog.log(.render, "surface draw")
        ghostty_surface_draw(s)
    }

    func refresh() {
        guard let s = surface else { return }
        TerminalDebugLog.log(.render, "surface refresh")
        ghostty_surface_refresh(s)
    }

    func setSize(width: UInt32, height: UInt32) {
        guard let s = surface else {
            TerminalDebugLog.log(.metrics, "surface setSize ignored: missing surface")
            return
        }
        TerminalDebugLog.log(.metrics, "surface setSize \(width)x\(height)")
        ghostty_surface_set_size(s, width, height)
    }

    func setContentScale(x: Double, y: Double) {
        guard let s = surface else {
            TerminalDebugLog.log(.metrics, "surface contentScale ignored: missing surface")
            return
        }
        TerminalDebugLog.log(.metrics, "surface contentScale x=\(String(format: "%.2f", x)) y=\(String(format: "%.2f", y))")
        ghostty_surface_set_content_scale(s, x, y)
    }

    func size() -> TerminalGridMetrics? {
        guard let s = surface else {
            TerminalDebugLog.log(.metrics, "surface size query ignored: missing surface")
            return nil
        }
        let metrics = TerminalGridMetrics(ghostty_surface_size(s))
        TerminalDebugLog.log(.metrics, "surface size \(metrics.debugSummary)")
        return metrics
    }

    // MARK: - State

    func setFocus(_ focused: Bool) {
        guard let s = surface else { return }
        TerminalDebugLog.log(.lifecycle, "surface focus=\(focused)")
        ghostty_surface_set_focus(s, focused)
    }

    func setColorScheme(_ scheme: ghostty_color_scheme_e) {
        guard let s = surface else { return }
        TerminalDebugLog.log(.lifecycle, "surface colorScheme=\(scheme.rawValue)")
        ghostty_surface_set_color_scheme(s, scheme)
    }

    func setOcclusion(_ visible: Bool) {
        guard let s = surface else { return }
        TerminalDebugLog.log(.lifecycle, "surface occlusion visible=\(visible)")
        ghostty_surface_set_occlusion(s, visible)
    }

    // MARK: - Text & Selection

    typealias SelectionResult = TerminalCellText

    func readGhosttyText(
        _ read: (ghostty_surface_t, UnsafeMutablePointer<ghostty_text_s>) -> Bool,
    ) -> TerminalCellText? {
        guard let s = surface else { return nil }
        var out = ghostty_text_s()
        guard read(s, &out) else { return nil }
        defer { ghostty_surface_free_text(s, &out) }
        let text = out.text.flatMap { ptr -> String? in
            guard out.text_len > 0 else { return nil }
            return String(decoding: UnsafeRawBufferPointer(start: ptr, count: Int(out.text_len)), as: UTF8.self)
        } ?? ""
        return TerminalCellText(
            text: text,
            firstBaseline: CGPoint(x: out.tl_px_x, y: out.tl_px_y),
            offsetStart: Int(out.offset_start),
            offsetLength: Int(out.offset_len),
        )
    }

    public func hasSelection() -> Bool {
        guard let s = surface else {
            TerminalDebugLog.log(.input, "surface selection query ignored: missing surface")
            return false
        }
        let result = ghostty_surface_has_selection(s)
        TerminalDebugLog.log(.input, "surface hasSelection=\(result)")
        return result
    }

    public func readSelection() -> String? {
        readSelectionResult()?.text
    }

    func readSelectionResult() -> SelectionResult? {
        guard let result = readGhosttyText({ ghostty_surface_read_selection($0, $1) }) else {
            TerminalDebugLog.log(.input, "surface readSelection returned nil")
            return nil
        }
        TerminalDebugLog.log(.input, "surface readSelection bytes=\(result.text.utf8.count) lines=\(TerminalInputText.lineCount(in: result.text)) offset=\(result.offsetStart)+\(result.offsetLength)")
        return result
    }

    /// Plain text of the screen (scrollback + active area) from `row` to the end, without
    /// altering selection or mouse state. Soft-wrapped rows join without a separator; hard
    /// breaks become `"\n"`. Returns nil for negative rows, rejected reads, or a freed surface.
    public func readScreenText(fromRow row: Int = 0) -> String? {
        guard row >= 0, row <= Int(UInt32.max) else { return nil }
        let start = row == 0
            ? ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
            : ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_EXACT, x: 0, y: UInt32(row))
        let end = ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
        let selection = ghostty_selection_s(top_left: start, bottom_right: end, rectangle: false)
        return readGhosttyText { ghostty_surface_read_text($0, selection, $1) }?.text
    }

    // MARK: - IME

    func imePoint() -> (x: Double, y: Double, width: Double, height: Double) {
        var (x, y, w, h) = (0.0, 0.0, 0.0, 0.0)
        if let s = surface {
            ghostty_surface_ime_point(s, &x, &y, &w, &h)
        }
        TerminalDebugLog.log(.ime, "surface imePoint x=\(String(format: "%.2f", x)) y=\(String(format: "%.2f", y)) width=\(String(format: "%.2f", w)) height=\(String(format: "%.2f", h))")
        return (x, y, w, h)
    }

    // MARK: - Quicklook Word (Apple-only)

    #if canImport(UIKit) || canImport(AppKit)
        typealias QuicklookWordResult = TerminalCellText

        func quicklookWord() -> QuicklookWordResult? {
            guard let result = readGhosttyText({ ghostty_surface_quicklook_word($0, $1) }) else {
                TerminalDebugLog.log(.input, "surface quicklookWord returned nil")
                return nil
            }
            TerminalDebugLog.log(.input, "surface quicklookWord word=\(TerminalDebugLog.describe(result.text)) offset=\(result.offsetStart)+\(result.offsetLength) pointX=\(String(format: "%.2f", result.pointX)) pointY=\(String(format: "%.2f", result.pointY))")
            return result
        }

        func selectionContainsQuicklookWord() -> Bool {
            guard let selected = readSelectionResult(), let word = quicklookWord(),
                  !word.text.isEmpty, word.offsetLength > 0
            else { return false }
            let contains = word.offsetStart >= selected.offsetStart
                && word.offsetStart + word.offsetLength <= selected.offsetStart + selected.offsetLength
            TerminalDebugLog.log(.input, "surface selectionContainsQuicklookWord=\(contains) selection=\(selected.offsetStart)+\(selected.offsetLength) word=\(word.offsetStart)+\(word.offsetLength)")
            return contains
        }
    #endif

    // MARK: - Smooth Scrolling (Patches/ghostty/0022 & 0023)

    func setSmoothScrolling(_ enabled: Bool) {
        guard let s = surface else { return }
        TerminalDebugLog.log(.input, "surface smoothScrolling=\(enabled)")
        ghostty_surface_set_smooth_scroll(s, enabled)
    }

    func smoothScrollPosition() -> TerminalSmoothScrollPosition? {
        guard let s = surface else { return nil }
        var out = ghostty_surface_smooth_scroll_s()
        ghostty_surface_smooth_scroll(s, &out)
        guard out.cell_height > 0 else { return nil }
        return TerminalSmoothScrollPosition(
            isAvailable: out.available,
            row: Int(out.row),
            maxRow: Int(out.max_row),
            fraction: out.fraction,
            cellHeight: Int(out.cell_height),
        )
    }

    /// Moves the viewport by raw `pixels` (positive toward scrollback), bypassing multipliers and mouse reporting.
    func smoothScroll(byPixels pixels: Double) {
        guard let s = surface, pixels != 0 else { return }
        ghostty_surface_smooth_scroll_by(s, pixels)
    }

    /// Numbered variant of `smoothScroll(byPixels:)` tracked by `smoothScrollPresented()`.
    func smoothScrollTracked(byPixels pixels: Double) {
        guard let s = surface, pixels != 0 else { return }
        ghostty_surface_smooth_scroll_by_tracked(s, pixels)
    }

    /// Lock-free check for whether a frame holding the last `smoothScrollTracked(byPixels:)` has been queued to present.
    func smoothScrollPresented() -> Bool {
        guard let s = surface else { return true }
        return ghostty_surface_smooth_scroll_presented(s)
    }

    // MARK: - Process (stubs on pinned Ghostty 1.3.1 — Patches/ghostty/0002)

    var foregroundPid: pid_t? {
        guard let s = surface else { return nil }
        let pid = ghostty_surface_foreground_pid(s)
        return pid == 0 ? nil : pid_t(pid)
    }

    var ttyName: String? {
        guard let s = surface else { return nil }
        let str = ghostty_surface_tty_name(s)
        defer { ghostty_string_free(str) }
        guard let ptr = str.ptr, str.len > 0 else { return nil }
        return String(decoding: UnsafeRawBufferPointer(start: ptr, count: Int(str.len)), as: UTF8.self)
    }

    // MARK: - Lifecycle

    func free() {
        guard let s = surface else { return }
        TerminalDebugLog.log(.lifecycle, "surface free")
        surface = nil
        ghostty_surface_free(s)
    }
}
