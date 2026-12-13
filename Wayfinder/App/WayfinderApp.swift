import SwiftUI

@main
struct WayfinderApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var controller = HikeController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(controller: controller)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await controller.appBecameActive() }
                #if DEBUG
                // Lets the simulator exercise Start without a tap: `simctl launch … -autostart`.
                if ProcessInfo.processInfo.arguments.contains("-autostart"), controller.phase == .idle {
                    controller.start()
                }
                #endif
            case .background:
                controller.appEnteredBackground()
            default:
                break
            }
        }
    }
}

/// iOS relaunches the app in the background when the map download finishes
/// while the app is suspended; this hands the completion handler to the downloader.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == MapDownloader.sessionIdentifier else {
            completionHandler()
            return
        }
        MapDownloader.shared.backgroundEventsCompletion = completionHandler
        MapDownloader.shared.reconnect()
    }
}
