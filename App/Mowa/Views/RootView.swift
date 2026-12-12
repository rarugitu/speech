import SwiftUI

struct RootView: View {
    @Environment(SessionController.self) private var controller
    @AppStorage(SettingsKey.didCompleteOnboarding) private var didCompleteOnboarding = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if didCompleteOnboarding {
                SessionListView()
            } else {
                FirstLaunchView { didCompleteOnboarding = true }
            }
        }
        // Live text only while the app is in the foreground (FR-2).
        .onChange(of: scenePhase, initial: true) { _, phase in
            controller.setAppActive(phase == .active)
        }
        .task(id: didCompleteOnboarding) {
            guard didCompleteOnboarding else { return }
            // Models load when the app opens (NFR-9); then finish any session
            // that was interrupted by a crash or kill (NFR-8).
            await controller.prepareEngines()
            await controller.recoverInterruptedSessions()
        }
    }
}
