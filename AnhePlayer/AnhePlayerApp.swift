import SwiftUI

@MainActor
private final class AppState: ObservableObject {
    let sources: SourceLibrary
    let listening: ListeningLibrary
    let player: Player
    init() {
        let sources = SourceLibrary(), listening = ListeningLibrary()
        self.sources = sources; self.listening = listening
        player = Player(sources: sources, listening: listening)
    }
}

@main
@MainActor
struct AnhePlayerApp: App {
    @StateObject private var state = AppState()
    var body: some Scene {
        WindowGroup {
            LibraryView().environmentObject(state.sources).environmentObject(state.player).environmentObject(state.listening)
                .task { await state.sources.restore() }
        }
    }
}
