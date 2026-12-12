import SwiftUI
import SwiftData

@main
struct MowaApp: App {
    private let container: ModelContainer
    @State private var controller: SessionController

    init() {
        let container = PersistenceStack.makeContainer()
        self.container = container
        _controller = State(initialValue: SessionController(container: container))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(controller)
        }
        .modelContainer(container)
    }
}
