import Foundation

@inline(__always)
func terminalRunOnMain(_ operation: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated { operation() }
        return
    }
    terminalRunOnMainNextTurn(operation)
}

/// Always defers to the next main-queue turn so layout-driven `@Published` updates
/// land outside SwiftUI's active view-update pass while preserving FIFO order.
@inline(__always)
func terminalRunOnMainNextTurn(_ operation: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async {
        MainActor.assumeIsolated { operation() }
    }
}
