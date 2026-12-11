import UIKit
import ExactKit

@main
final class FolioDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Folio", sessionRole: session.role)
        config.delegateClass = FolioScene.self
        return config
    }
}

final class FolioScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var session: ExactSession?

    func scene(_ scene: UIScene, willConnectTo connection: UISceneSession,
               options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let app = ExactEmbedComposition.app
        let writing = app.makeSession(label: "main")
        session = writing
        let root = UIViewController()
        root.view = ExactView(session: writing)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = root
        self.window = window
        window.makeKeyAndVisible()
    }
}
