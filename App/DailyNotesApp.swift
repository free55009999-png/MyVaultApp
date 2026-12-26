import SwiftUI

@main
struct DailyNotesApp: App {
    @StateObject private var session = VaultSessionManager()
    @StateObject private var notesStore = NotesStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootContainerView()
                .environmentObject(session)
                .environmentObject(notesStore)
                .environment(\.layoutDirection, .rightToLeft)
                .onChange(of: scenePhase) { newPhase in
                    session.handleScenePhaseChange(newPhase)
                }
        }
    }
}
