import SwiftUI

@main
struct PickupApp: App {
    @StateObject private var store = Store.shared

    init() {
        PickupTask.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Ink.accent)
        }
    }
}
