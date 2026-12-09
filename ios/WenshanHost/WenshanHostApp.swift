import SwiftUI
import UIKit

@main
struct WenshanHostApp: App {
    @UIApplicationDelegateAdaptor(WenshanAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

final class WenshanAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        IOSClipboardService.hostShared.start(allowed: true)
        application.registerForRemoteNotifications()
        return true
    }

    /// 收到 CloudKit 静默推送后提前增量同步到 App Group，让键盘弹出时可直接看到最新记录。
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        IOSClipboardService.hostShared.start(allowed: true)
        await IOSClipboardService.hostShared.syncNow()
        return .newData
    }
}
