import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo _: UISceneSession,
        options _: UIScene.ConnectionOptions,
    ) {
        guard let windowScene = scene as? UIWindowScene else {
            return
        }

        let window = makeWindow(for: windowScene)
        window.backgroundColor = .systemBackground
        window.rootViewController = UINavigationController(rootViewController: ViewController())
        window.makeKeyAndVisible()
        self.window = window
    }

    private func makeWindow(for scene: UIWindowScene) -> UIWindow {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                UITestTouchLog.shared.start()
                return UITestWindow(windowScene: scene)
            }
        #endif
        return UIWindow(windowScene: scene)
    }
}
