//
//  TerminalViewRepresentable.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import CoreGraphics
import Foundation
import SwiftUI

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@MainActor
struct TerminalViewRepresentable {
    let context: TerminalViewState
    let controller: TerminalController
    let configuration: TerminalSurfaceOptions
    /// Stored input rather than read off `context` so SwiftUI runs the update
    /// pass when visibility toggles (class-property changes are invisible to it).
    let isSurfaceVisible: Bool
    let focusBinding: TerminalFocusBinding?
    #if canImport(UIKit)
        #if !targetEnvironment(macCatalyst)
            /// Stored like `isSurfaceVisible` so accessory-item changes trigger updates.
            var inputAccessoryItems = TerminalInputAccessoryItem.defaultItems
        #endif
    #endif

    private func makeView() -> TerminalView {
        let view = context.makePlatformView?() ?? TerminalView(frame: .zero)
        apply(to: view, initial: true)
        return view
    }

    private func apply(to view: TerminalView, initial: Bool) {
        configureView(view, initial: initial)
        let binding = focusBinding
        view.focusBridge.onFocusChange = { focused in
            binding?.setFocused(focused)
        }
        #if canImport(UIKit)
            // synchronizeFocus requires a window; replay when the view attaches.
            view.focusBridge.onWindowAttach = { [weak view] in
                guard let view else { return }
                Self.synchronizeFocus(view, with: binding)
            }
        #endif
        Self.synchronizeFocus(view, with: binding)
    }

    private static func dismantle(_ view: TerminalView) {
        view.focusBridge.onFocusChange = nil
        #if canImport(UIKit)
            view.focusBridge.onWindowAttach = nil
        #endif
    }

    func configureView(_ view: TerminalView, initial: Bool) {
        // SwiftUI reuses the platform view when only `context` changes (tab swap
        // without `.id`): switch the delegate before any rebuild and detach the old state.
        let outgoing = (view.delegate as? TerminalViewState).flatMap { $0 === context ? nil : $0 }
        if initial || outgoing != nil {
            if let outgoing {
                if outgoing.attachedView === view { outgoing.attachedView = nil }
                if outgoing.surface === view.surface { outgoing.surface = nil }
            }
            view.delegate = context
        }

        if context.attachedView !== view {
            context.attachedView = view
        }

        if view.controller !== controller {
            view.controller = controller
        }

        // Unconditional: coordinator.didSet gates rebuilds on isEquivalent,
        // which intentionally ignores resizeThrottleMilliseconds.
        view.configuration = configuration

        // Same controller and equivalent configuration: adopt the existing surface.
        if outgoing != nil, let surface = view.surface, context.surface !== surface {
            context.terminalDidAttachSurface(surface)
            if let fontSize = view.core.fontSize {
                context.terminalDidChangeFontSize(fontSize.points)
            }
        }

        // Forward only changes so SwiftUI updates do not revert imperative setSurfaceVisible calls.
        if view.core.hostDeclaredDisplayVisible != isSurfaceVisible {
            view.core.hostDeclaredDisplayVisible = isSurfaceVisible
            view.setSurfaceVisible(isSurfaceVisible)
        }

        #if canImport(UIKit)
            #if !targetEnvironment(macCatalyst)
                if view.inputAccessoryItems != inputAccessoryItems {
                    view.inputAccessoryItems = inputAccessoryItems
                }
            #endif
        #endif
    }

    static func synchronizeFocus(_ view: TerminalView, with binding: TerminalFocusBinding?) {
        guard let binding else { return }
        DispatchQueue.main.async { [weak view] in
            // Acquire-only: SwiftUI can reset an unanchored FocusState to nil, so
            // treating false as resign would drop focus after clicks or keyboard opens.
            if let view, binding.isFocused {
                _ = view.acquireProgrammaticFocus()
            }
        }
    }
}

#if canImport(UIKit)
    extension TerminalViewRepresentable: UIViewRepresentable {
        func makeUIView(context _: Context) -> TerminalView { makeView() }
        func updateUIView(_ view: TerminalView, context _: Context) { apply(to: view, initial: false) }
        static func dismantleUIView(_ view: TerminalView, coordinator _: ()) { dismantle(view) }
    }
#elseif canImport(AppKit)
    extension TerminalViewRepresentable: NSViewRepresentable {
        func makeNSView(context _: Context) -> TerminalView { makeView() }
        func updateNSView(_ view: TerminalView, context _: Context) { apply(to: view, initial: false) }
        static func dismantleNSView(_ view: TerminalView, coordinator _: ()) { dismantle(view) }
    }
#endif

@MainActor
struct TerminalFocusBinding {
    private let read: () -> Bool
    private let write: (Bool) -> Void

    var isFocused: Bool { read() }

    func setFocused(_ focused: Bool) {
        guard read() != focused else { return }
        write(focused)
    }

    static func bool(_ binding: FocusState<Bool>.Binding) -> TerminalFocusBinding {
        TerminalFocusBinding(read: { binding.wrappedValue }, write: { binding.wrappedValue = $0 })
    }

    static func optional<Value: Hashable>(
        _ binding: FocusState<Value?>.Binding,
        equals value: Value,
    ) -> TerminalFocusBinding {
        TerminalFocusBinding(
            read: { binding.wrappedValue == value },
            write: { binding.wrappedValue = $0 ? value : nil },
        )
    }
}
