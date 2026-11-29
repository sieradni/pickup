import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView {
            NowView()
                .tabItem { Label("Now", systemImage: "moon.stars.fill") }
            TrendsView()
                .tabItem { Label("Trends", systemImage: "chart.bar.fill") }
            LogView()
                .tabItem { Label("Log", systemImage: "list.bullet") }
        }
        .tint(Ink.text)
        .onAppear(perform: styleTabBar)
        .task {
            await store.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20 * 1_000_000_000)
                store.tick(Date())
            }
        }
        .onChange(of: phase) { _, next in
            switch next {
            case .active:
                Task { await store.refresh() }
            case .background:
                store.noteBackground()
            default:
                break
            }
        }
    }

    private func styleTabBar() {
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor(Ink.bg)
        appearance.shadowColor = .clear
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }
}
