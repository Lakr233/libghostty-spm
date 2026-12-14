import Darwin
import Foundation

/// Runtime assets required by Ghostty's exec backend.
///
/// The package owns these assets and always points libghostty at this immutable
/// bundle location before the C runtime initializes. User-level Ghostty
/// resources and configuration are never consulted.
public enum GhosttyRuntimeResources {
    /// The package-bundled Ghostty resource directory.
    ///
    /// Ghostty expects shell integration below this directory and its compiled
    /// terminfo database in a sibling `terminfo` directory.
    public static var directoryURL: URL? {
        Bundle.ghosttyTerminal.url(forResource: "Ghostty", withExtension: nil)
    }

    /// The compiled terminfo database exported to child shells by Ghostty.
    public static var terminfoDirectoryURL: URL? {
        Bundle.ghosttyTerminal.url(forResource: "terminfo", withExtension: nil)
    }

    static func configureEnvironment() {
        guard let path = directoryURL?.path else { return }
        setenv("GHOSTTY_RESOURCES_DIR", path, 1)
    }
}

extension Bundle {
    /// This target's resource bundle, wherever the host put it.
    ///
    /// SwiftPM's generated `Bundle.module` looks next to the main executable
    /// (for a macOS app, the `.app` root, which a signed app cannot carry),
    /// then at the absolute build path, then traps. Apps assembled from
    /// `swift build` copy the bundle into `Contents/Resources`, so check
    /// there first; `.module` still covers tests, Xcode builds, and CLIs.
    static let ghosttyTerminal: Bundle = ghosttyTerminalBundle(in: Bundle.main.resourceURL) ?? .module

    /// The `<package>_GhosttyTerminal.bundle` in `directory`, if any.
    static func ghosttyTerminalBundle(in directory: URL?) -> Bundle? {
        guard let directory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              let name = names.sorted().first(where: { $0.hasSuffix("_GhosttyTerminal.bundle") })
        else { return nil }
        return Bundle(url: directory.appendingPathComponent(name))
    }
}
