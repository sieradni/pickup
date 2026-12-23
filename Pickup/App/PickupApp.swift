import SwiftUI

@main
struct PickupApp: App {
    @StateObject private var store = PickupApp.opening

    init() {
        PickupTask.register()
    }

    @MainActor
    private static var opening: Store {
#if DEBUG
        if let demo = Demo.store() { return demo }
#endif
        return .shared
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
