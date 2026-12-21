import Foundation

private actor QishuiBatchRequests {
    private(set) var paths: [String] = []
    func record(_ path: String) { paths.append(path) }
}

enum QishuiBatchSmoke {
    static func run() async throws {
        let id = "9876543210987654321"
        let song = #"{"base_info":{"id":9876543210987654321,"name":"安全目录"},"vid":"top_01","player_info":{"access_token":true,"full":{"vid":"full_02","url":"https://excluded.invalid/audio","bit_rates":[{"br":"320000","size":12345,"quality":"high","url":"https://excluded.invalid/file","token":true}]}}}"#
        let payload = Data(#"{"err_no":0,"data":{"result_groups":[{"id":"tracks","data":[{"entity":{"track":\#(song)}}]}]}}"#.utf8)
        let page = try QishuiCatalog.parse(payload)
        let info = page.tracks[0].sourceData!
        precondition(page.tracks[0].sourceId == id && info.qishui?.vid == "top_01")
        precondition(info.qishui?.bitRates == [.init(br: 320000, size: 12345, quality: "high")])
        precondition(info.meta.qualitys.isEmpty)
        let encoded = try JSONEncoder().encode(info)
        let text = String(decoding: encoded, as: UTF8.self)
        precondition(!text.contains("excluded.invalid") && !text.contains("player_info") && !text.contains("access_token"))
        let restored = try JSONDecoder().decode(MusicInfo.self, from: encoded)
        precondition(restored == info)
        let old = try JSONDecoder().decode(MusicInfo.QishuiFields.self, from: Data(#"{"artists":[],"duration":12}"#.utf8))
        precondition(old.vid == nil && old.bitRates == nil)
        let invalid = try JSONDecoder().decode(MusicInfo.QishuiFields.BitRate.self, from: Data(#"{"br":-1,"size":"999999999999999999999","quality":"bad\nvalue","url":"private"}"#.utf8))
        precondition(invalid.isEmpty)

        let artist = #"{"entity":{"artist":{"base_info":{"id":9876543210987654321,"full_display_name":"<em>歌手</em>","count_tracks":"9"}}}}"#
        let artistsData = Data(#"{"err_no":0,"data":{"result_groups":[{"id":"albums","data":{}},{"id":"artists","has_more":true,"data":[\#(artist),\#(artist)]}]}}"#.utf8)
        let artists = try QishuiCatalog.parseArtists(artistsData, offset: 15)
        precondition(artists.items.count == 1 && artists.items[0].artistID == id && artists.items[0].name == "歌手")
        precondition(artists.nextOffset == 17 && artists.items[0].songCount == 9)
        let tracksData = Data(#"{"err_no":0,"data":{"tracks":[\#(song),\#(song)],"has_more":"true"}}"#.utf8)
        let tracks = try QishuiCatalog.parseArtistTracks(tracksData, offset: 30)
        precondition(tracks.tracks.count == 1 && tracks.nextOffset == 32)
        precondition(tracks.tracks[0].sourceData?.qishui?.vid == "top_01")
        do { _ = try QishuiCatalog.parseArtists(Data(#"{"err_no":7}"#.utf8), offset: 0); preconditionFailure("业务错误不能当空列表") }
        catch { }
        do { _ = try QishuiCatalog.parseArtistTracks(tracksData, offset: -1); preconditionFailure("负页码应拒绝") }
        catch { precondition(error is PlayerIssue) }

        let requests = QishuiBatchRequests()
        let catalog = QishuiCatalog { request in
            let path = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.percentEncodedPath
            await requests.record(path)
            if path.hasSuffix("/client/token/get/") { return (Data(#"{"err_no":0,"client_token":"fixture-only"}"#.utf8), 200) }
            precondition(request.value(forHTTPHeaderField: "access-token") == "fixture-only")
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            if path.hasSuffix("/artist/tracks/") {
                precondition(body["artist_id"] as? String == id && body["cursor"] as? String == "30")
                return (tracksData, 200)
            }
            precondition(body["search_type"] as? String == "artist" && body["cursor"] as? String == "15")
            return (artistsData, 200)
        }
        let remoteArtists = try await catalog.searchArtists("歌手", offset: 15)
        let remoteTracks = try await catalog.artistTracks(id, offset: 30)
        precondition(remoteArtists.items == artists.items && remoteTracks.tracks == tracks.tracks)
        let paths = await requests.paths
        precondition(paths.filter { $0.hasSuffix("/client/token/get/") }.count == 1)
        print("汽水取流白名单、旧参数兼容、歌手目录原始游标与公共令牌：通过")
    }
}
