//
//  TerminalStickyModifierState.swift
//  libghostty-spm
//

#if canImport(UIKit)
    #if !targetEnvironment(macCatalyst)
        import Foundation
        import UIKit

        /// Sticky modifier supported by ``UITerminalView`` on iOS.
        public enum TerminalPublicStickyModifier: String, Sendable {
            case ctrl
            case alt
            case command
        }

        /// Activation state of a sticky modifier.
        public enum TerminalPublicStickyActivation: String, Sendable {
            case inactive
            case armed
            case locked
        }

        @MainActor
        final class TerminalStickyModifierState {
            typealias Modifier = TerminalPublicStickyModifier
            typealias Activation = TerminalPublicStickyActivation

            private static let modifierFlags: [(Modifier, TerminalInputModifiers)] = [
                (.ctrl, .ctrl),
                (.alt, .alt),
                (.command, .super_),
            ]

            private var activations: [Modifier: Activation] = [:]
            private var lastTap: [Modifier: Date] = [:]
            private let doubleTapInterval: TimeInterval = 0.3

            /// Host callback (`setStickyModifierChangeHandler`), separate from `onBarChange` so the lazy bar never overwrites it.
            var onChange: (() -> Void)?
            var onBarChange: (() -> Void)?

            var ctrl: Activation { self[.ctrl] }
            var alt: Activation { self[.alt] }
            var command: Activation { self[.command] }

            subscript(_ modifier: Modifier) -> Activation {
                activations[modifier] ?? .inactive
            }

            var hasActiveModifiers: Bool {
                activations.values.contains { $0 != .inactive }
            }

            func toggle(_ modifier: Modifier) {
                let now = Date()
                let next: Activation = switch self[modifier] {
                case .inactive:
                    .armed
                case .armed:
                    now.timeIntervalSince(lastTap[modifier] ?? .distantPast) < doubleTapInterval
                        ? .locked
                        : .inactive
                case .locked:
                    .inactive
                }
                activations[modifier] = next
                lastTap[modifier] = now
                notifyChange()
            }

            func consumeForNextKey() -> TerminalInputModifiers {
                var mods = TerminalInputModifiers()
                var hasArmed = false
                for (modifier, flag) in Self.modifierFlags {
                    let state = self[modifier]
                    if state != .inactive { mods.insert(flag) }
                    if state == .armed {
                        activations[modifier] = .inactive
                        hasArmed = true
                    }
                }
                if hasArmed { notifyChange() }
                return mods
            }

            func reset() {
                guard hasActiveModifiers else { return }
                activations.removeAll()
                notifyChange()
            }

            private func notifyChange() {
                onChange?()
                onBarChange?()
            }
        }

        @MainActor
        public extension UITerminalView {
            /// Toggle the sticky activation for `modifier` (tap to arm, double-tap to lock).
            func toggleStickyModifier(_ modifier: TerminalPublicStickyModifier) {
                stickyModifiers.toggle(modifier)
            }

            /// Read the current sticky activation for `modifier`.
            func stickyActivation(
                for modifier: TerminalPublicStickyModifier,
            ) -> TerminalPublicStickyActivation {
                stickyModifiers[modifier]
            }

            /// True iff any modifier is `.armed` or `.locked`.
            var hasActiveStickyModifiers: Bool {
                stickyModifiers.hasActiveModifiers
            }

            /// Clear all sticky activation. No-op when nothing is active.
            func resetStickyModifiers() {
                stickyModifiers.reset()
            }

            /// Subscribe to sticky-state changes. Replaces any prior closure; pass `nil` to detach.
            func setStickyModifierChangeHandler(_ handler: (() -> Void)?) {
                stickyModifiers.onChange = handler
            }
        }
    #endif
#endif
