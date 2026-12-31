import SwiftUI

@MainActor
private final class AppState: ObservableObject {
    let sources: SourceLibrary
    let listening: ListeningLibrary
    let playlists: LocalPlaylists
    let onlinePlaylistFavorites: OnlinePlaylistFavorites
    let radioFavorites: RadioFavorites
    let localMusic = LocalMusic()
    let downloads: OfflineDownloads
    let player: Player
    let webDAV: WebDAVSync
    let netease = NeteaseAccount()
    init() {
        AppDiagnostics.shared.record(.app, .launch)
        let sources = SourceLibrary(), listening = ListeningLibrary()
        let playlists = LocalPlaylists(), radioFavorites = RadioFavorites()
        self.sources = sources; self.listening = listening
        self.playlists = playlists; self.radioFavorites = radioFavorites
        let onlineFavorites = OnlinePlaylistFavorites()
        self.onlinePlaylistFavorites = onlineFavorites
        let downloads = OfflineDownloads(sources: sources)
        self.downloads = downloads
        player = Player(sources: sources, listening: listening, localMusic: localMusic.files, offlineDownloads: downloads.files)
        webDAV = WebDAVSync(playlists: playlists, listening: listening, radio: radioFavorites,
                            onlineFavorites: onlineFavorites, sourceStore: sources)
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
                .environmentObject(state.onlinePlaylistFavorites)
                .environmentObject(state.downloads).environmentObject(state.webDAV).environmentObject(state.netease)
                .onReceive(state.radioFavorites.$stations) { state.player.updateRadioFavorites($0) }
                .onReceive(state.downloads.$presentationVersions) { state.player.updateDownloadedArtworkVersions($0) }
                .onReceive(state.localMusic.$presentationVersions) { state.player.updateLocalArtworkVersions($0) }
                .task {
                    async let restoreSources: Void = state.sources.restore()
                    async let reloadLocal: Void = state.localMusic.reload()
                    async let reloadDownloads: Void = state.downloads.reload()
                    _ = await (restoreSources, reloadLocal, reloadDownloads)
                    if !Task.isCancelled { AppDiagnostics.shared.record(.app, .restoreFinished) }
                    state.player.attemptAutoResumeOnLaunch(isForeground: scenePhase == .active)
                }
                .onAppear { state.webDAV.setForeground(scenePhase == .active) }
                .onChange(of: scenePhase) { phase in
                    switch phase {
                    case .active: AppDiagnostics.shared.record(.app, .active)
                    case .inactive: AppDiagnostics.shared.record(.app, .inactive)
                    case .background: AppDiagnostics.shared.record(.app, .background)
                    @unknown default: break
                    }
                    state.webDAV.setForeground(phase == .active)
                    if phase == .active { state.player.attemptAutoResumeOnLaunch(isForeground: true) }
                    else { state.player.savePlaybackPosition() }
                }
        }
    }
}
