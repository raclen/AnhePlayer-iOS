import SwiftUI

@MainActor
private final class AppState: ObservableObject {
    let sources: SourceLibrary
    let listening: ListeningLibrary
    let playlists = LocalPlaylists()
    let radioFavorites = RadioFavorites()
    let localMusic = LocalMusic()
    let downloads: OfflineDownloads
    let player: Player
    init() {
        let sources = SourceLibrary(), listening = ListeningLibrary()
        self.sources = sources; self.listening = listening
        let downloads = OfflineDownloads(sources: sources)
        self.downloads = downloads
        player = Player(sources: sources, listening: listening, localMusic: localMusic.files, offlineDownloads: downloads.files)
    }
}

@main
@MainActor
struct AnhePlayerApp: App {
    @StateObject private var state = AppState()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            LibraryView().environmentObject(state.sources).environmentObject(state.player).environmentObject(state.listening)
                .environmentObject(state.playlists).environmentObject(state.radioFavorites).environmentObject(state.localMusic)
                .environmentObject(state.downloads)
                .onReceive(state.radioFavorites.$stations) { state.player.updateRadioFavorites($0) }
                .onReceive(state.downloads.$presentationVersions) { state.player.updateDownloadedArtworkVersions($0) }
                .task { await state.sources.restore() }
                .task { await state.localMusic.reload() }
                .task { await state.downloads.reload() }
                .onChange(of: scenePhase) { phase in
                    if phase != .active { state.player.savePlaybackPosition() }
                }
        }
    }
}
