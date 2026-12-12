import SwiftUI

struct RootView: View {
    @Environment(SessionController.self) private var controller
    @AppStorage(SettingsKey.didCompleteOnboarding) private var didCompleteOnboarding = false

    var body: some View {
        Group {
            if didCompleteOnboarding {
                SessionListView()
            } else {
                FirstLaunchView { didCompleteOnboarding = true }
            }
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
