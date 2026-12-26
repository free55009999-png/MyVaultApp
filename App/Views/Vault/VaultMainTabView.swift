import SwiftUI

/// Main unlocked vault interface with dedicated Photos, Videos, and Security Settings tabs.
struct VaultMainTabView: View {
    @EnvironmentObject private var session: VaultSessionManager
    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            MediaSectionView(kind: .photo)
                .tabItem {
                    Label("الصور", systemImage: "photo.on.rectangle.angled")
                }
                .tag(0)

            MediaSectionView(kind: .video)
                .tabItem {
                    Label("الفيديو", systemImage: "play.rectangle.on.rectangle")
                }
                .tag(1)

            VaultSettingsView()
                .tabItem {
                    Label("الأمان والإعدادات", systemImage: "lock.shield")
                }
                .tag(2)
        }
        .tint(Color(red: 0.16, green: 0.56, blue: 0.96))
    }
}
