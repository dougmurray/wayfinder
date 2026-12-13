import SwiftUI

@main
struct WayfinderApp: App {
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
