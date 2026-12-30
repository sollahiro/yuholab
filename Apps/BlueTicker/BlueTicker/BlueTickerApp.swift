import SwiftData
import SwiftUI
import UIKit

@main
struct BlueTickerApp: App {
    @UIApplicationDelegateAdaptor(OrientationDelegate.self) private var orientationDelegate
    private let modelContainer: ModelContainer
    static let sharedContainer: ModelContainer = makeWatchlistContainer()

    init() {
        Theme.applyChrome()
        modelContainer = Self.sharedContainer
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(modelContainer)
    }

    /// 同じ Apple ID の端末へリストを同期する。
    /// CloudKit が使えないときは、既存のローカル店に落とす。
    private static func makeWatchlistContainer() -> ModelContainer {
        let schema = Schema([WatchedCompany.self])
        let cloud = ModelConfiguration(schema: schema, cloudKitDatabase: .automatic)
        do {
            return try ModelContainer(for: schema, configurations: [cloud])
        } catch {
            let local = ModelConfiguration(schema: schema, cloudKitDatabase: .none)
            do {
                return try ModelContainer(for: schema, configurations: [local])
            } catch {
                fatalError("SwiftData の保存領域を開けませんでした: \(error)")
            }
        }
    }
}

/// iPhone は縦向きだけにする。iPhone Duo（短い辺が 450pt 以上）は、閉じた画面が横長なので向きを固定しない。
/// Info.plist の指定は機種で分けられないので、実行時に答える。
final class OrientationDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        let bounds = (window?.windowScene?.screen ?? UIScreen.main).bounds
        return min(bounds.width, bounds.height) >= 450 ? .allButUpsideDown : .portrait
    }
}
