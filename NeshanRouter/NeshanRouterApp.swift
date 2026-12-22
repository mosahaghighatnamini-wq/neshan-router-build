import SwiftUI

@main
struct NeshanRouterApp: App {
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.layoutDirection, .rightToLeft)
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        RouterViewModel.shared.onAppBecameActive()
                    }
                }
                .onAppear {
                    RouterViewModel.shared.onAppBecameActive()
                }
        }
    }
}
