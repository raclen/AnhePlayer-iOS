import SwiftUI

@MainActor
private final class AppState: ObservableObject {
    let sources: SourceLibrary
    let player: Player
    init() {
        let library = SourceLibrary()
        sources = library; player = Player(sources: library)
    }
}

@main
@MainActor
struct AnhePlayerApp: App {
    @StateObject private var state = AppState()
    var body: some Scene {
        WindowGroup {
            LibraryView().environmentObject(state.sources).environmentObject(state.player)
                .task { await state.sources.restore() }
        }
    }
}
