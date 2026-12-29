import RSApp
import UIKit

@main final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // ここには重いことを置かない。書けるまでの時間（P1）に、そのまま足される（§5.4 A）。
        IntentDoor.pick = { AppActions.pickNow() }
        IntentDoor.ask = { AppActions.askNow() }
        return true
    }
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: "Sheet", sessionRole: connectingSceneSession.role)
        c.delegateClass = SceneDelegate.self
        return c
    }
}

/// 窓 1 つ分。中身は全部 RSApp の `RootViewController` にある。
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var root: RootViewController? { window?.rootViewController as? RootViewController }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = SceneRequest.root(connectionOptions.userActivities.first { $0.activityType == SceneRequest.activity })
        self.window = window
        window.makeKeyAndVisible()
        open(connectionOptions.urlContexts)
    }
    func sceneDidBecomeActive(_ scene: UIScene) { root?.resume() }
    func sceneDidEnterBackground(_ scene: UIScene) { root?.suspend() }
    /// ほかのアプリの「共有 → ReadingSheet で開く」。
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) { open(URLContexts) }
    private func open(_ urls: Set<UIOpenURLContext>) { for c in urls { root?.open(url: c.url) } }
}
