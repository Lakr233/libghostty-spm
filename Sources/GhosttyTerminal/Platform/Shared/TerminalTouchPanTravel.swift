import CoreGraphics
import Foundation

/// What a touch pan scrolls at each report of its recognizer.
///
/// Touches that reach a busy main thread late arrive merged, and a whole drag can be reported as `.began` and
/// `.ended` alone: what those two carry has to scroll too, or the drag is lost.
///
/// A pan can also begin late, with a translation of zero however far the finger has gone: when SpringBoard, which has to
/// let an app's gestures through, kept this one for the 0.75 s it may, and when the main thread was busy from the
/// finger's landing until it had stopped. The recognizer reports only what the finger does after that.
enum TerminalTouchPanTravel {
    enum Report {
        case began
        case changed
        case ended
    }

    /// How far a finger goes before UIKit takes it for a pan. No translation ever has these points.
    static let recognitionDistance: CGFloat = 10

    /// Longer than UIKit takes to begin a pan once the finger has gone that far. On a simulator that was 60 ms at most,
    /// and 500 ms or more when it was late. What a fast finger does in those 60 ms, up to 28 points in a flick, is left
    /// out as ever, or every flick would go further.
    static let recognitionTime: TimeInterval = 0.2

    /// The part of `translation`, counted since it was last zeroed, to scroll now and take off the recognizer.
    static func taken(_ translation: CGPoint, at report: Report) -> CGPoint? {
        switch report {
        case .changed: translation
        case .began, .ended: translation == .zero ? nil : translation
        }
    }

    /// What the first `translation` of a pan leaves out of `fingerTravel`, the finger's way since it landed, if the pan
    /// began late: `delay` after the finger had gone the recognition distance.
    static func untold(by translation: CGPoint, of fingerTravel: CGPoint, delay: TimeInterval) -> CGPoint {
        guard delay > recognitionTime else { return .zero }
        return recognized(CGPoint(x: fingerTravel.x - translation.x, y: fingerTravel.y - translation.y))
    }

    /// `way` less the recognition distance: what a pan begun on time would tell of it.
    static func recognized(_ way: CGPoint) -> CGPoint {
        let distance = hypot(way.x, way.y)
        guard distance > recognitionDistance else { return .zero }
        let part = 1 - recognitionDistance / distance
        return CGPoint(x: way.x * part, y: way.y * part)
    }
}
