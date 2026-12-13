import XCTest
@testable import NativeNuvio

final class NativeModelTests: XCTestCase {
    func testProfileKeysKeepDefaultDataAndSeparateOtherProfiles() {
        XCTAssertEqual(NativeProfileStorage.key("native.saved", id: "default"), "native.saved")
        XCTAssertNotEqual(NativeProfileStorage.key("native.saved", id: "one"), NativeProfileStorage.key("native.saved", id: "two"))
    }
    func testCollectionNameNormalization() {
        XCTAssertEqual(NativeCollections.normalizedName("  Favorites  "), "Favorites")
        XCTAssertEqual(NativeCollections.normalizedName(String(repeating: "a", count: 90)).count, 60)
    }
    func testCatalogEndpointEscapesSearchAndPreservesManifestPrefix() throws {
        let addon = NativeAddon(url: "https://example.test/config/manifest.json", name: "Test", catalogs: [])
        let url = try XCTUnwrap(NativeLibrary.endpoint(addon, resource: "catalog", type: "movie", id: "popular", search: "a/b & c"))
        XCTAssertEqual(url.absoluteString, "https://example.test/config/catalog/movie/popular/search=a%2Fb%20%26%20c.json")
    }
    func testM3UDeduplicatesAndRejectsNonHTTPS() {
        let text = "#EXTM3U\n#EXTINF:-1,Channel One\nhttps://example.test/a.m3u8\nhttps://example.test/a.m3u8\nhttp://example.test/b\n"
        let channels = NativeM3U.parse(text)
        XCTAssertEqual(channels.count, 1)
        XCTAssertEqual(channels.first?.name, "Channel One")
    }
    func testExternalSubtitlesSRTAndVTT() {
        let srt = "1\r\n00:00:01,200 --> 00:00:03,000\r\n<i>Hello</i>\r\n\r\n2\r\n00:00:02,500 --> 00:00:04,000\r\nWorld\r\n"
        let cues = NativeSubtitleParser.parse(srt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(NativeSubtitleParser.caption(at: 2.75, cues: cues), "Hello\nWorld")
        XCTAssertEqual(NativeSubtitleParser.caption(at: 4, cues: cues), "")
        let vtt = "WEBVTT\n\n00:01.000 --> 00:02.000 align:start\nText\n"
        XCTAssertEqual(NativeSubtitleParser.parse(vtt).first?.text, "Text")
    }
    func testSubtitleRejectsInvalidTime() {
        XCTAssertNil(NativeSubtitleParser.timestamp("00:99.000"))
        XCTAssertNil(NativeSubtitleParser.timestamp("00:nan"))
        XCTAssertTrue(NativeSubtitleParser.parse("00:02.000 --> 00:01.000\nBackwards").isEmpty)
    }
    func testStreamRequiringHeadersIsNotAdvertisedAsPlayable() throws {
        let data = Data(#"{"url":"https://example.test/test.mp4","behaviorHints":{"proxyHeaders":{"request":{"Authorization":"test"}}}}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(NativeStream.self, from: data).playableURL)
    }
    func testPlaylistAttributesAndRelativeURL() throws {
        let text = "#EXTM3U\n#EXTINF:-1 group-title=\"News, Local\" tvg-id=\"channel1\",Test News\nlive/a.m3u8\n"
        let channels = NativeM3U.parse(text, baseURL: URL(string: "https://example.test/list.m3u"))
        XCTAssertEqual(channels.first?.name, "Test News")
        XCTAssertEqual(channels.first?.group, "News, Local")
        XCTAssertEqual(channels.first?.tvgID, "channel1")
        XCTAssertEqual(channels.first?.url.absoluteString, "https://example.test/live/a.m3u8")
    }
    func testDAVScopeRejectsCredentialLeaks() throws {
        let root = try XCTUnwrap(NativeDAVURL.root("https://example.test/media/"))
        XCTAssertNotNil(NativeDAVURL.resolve("video.mp4", folder: root, root: root))
        XCTAssertNil(NativeDAVURL.resolve("https://other.test/media/video.mp4", folder: root, root: root))
        XCTAssertNil(NativeDAVURL.resolve("/media-other/video.mp4", folder: root, root: root))
        XCTAssertNil(NativeDAVURL.resolve("/media/%2e%2e/private.mp4", folder: root, root: root))
    }
    func testDAVXMLParsing() throws {
        let root = try XCTUnwrap(NativeDAVURL.root("https://example.test/media/"))
        let data = Data(#"<d:multistatus xmlns:d="DAV:"><d:response><d:href>/media/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response><d:response><d:href>/media/file.mp4</d:href><d:propstat><d:prop><d:displayname>A &amp; B</d:displayname><d:getcontentlength>10</d:getcontentlength></d:prop></d:propstat></d:response></d:multistatus>"#.utf8)
        let entries = try NativeDAVParser.parse(data, folder: root, root: root)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.name, "A & B")
        XCTAssertEqual(entries.first?.size, 10)
    }
    func testAddonResourceNegotiation() throws {
        let json = #"{"url":"https://example.test/manifest.json","name":"Fixture","catalogs":[],"types":["movie","series"],"idPrefixes":["tt"],"resources":["meta",{"name":"stream","types":["series"],"idPrefixes":["tt123"]}]}"#
        let addon = try JSONDecoder().decode(NativeAddon.self, from: Data(json.utf8))
        XCTAssertTrue(addon.supports("meta", type: "movie", id: "tt999"))
        XCTAssertFalse(addon.supports("meta", type: "movie", id: "other"))
        XCTAssertTrue(addon.supports("stream", type: "series", id: "tt123:1:1"))
        XCTAssertFalse(addon.supports("stream", type: "movie", id: "tt123"))
        XCTAssertFalse(addon.supports("subtitles", type: "series", id: "tt123"))
        let roundTrip = try JSONDecoder().decode(NativeAddon.self, from: JSONEncoder().encode(addon))
        XCTAssertEqual(roundTrip, addon)
    }
    func testDownloadOwnershipAndProgress() {
        let media = NativeMedia(mediaID: "demo", type: "movie", name: "Demo", poster: nil, description: nil)
        let old = NativeDownload(id: UUID(), media: media, videoID: "demo", bytes: 25, status: "Downloading", expectedBytes: 100)
        XCTAssertEqual(old.ownerID, NativeProfileStorage.defaultID)
        XCTAssertEqual(old.fraction, 0.25)
        let new = NativeDownload(id: UUID(), media: media, videoID: "demo", bytes: 150, status: "Ready", expectedBytes: 100, profileID: "profile-two")
        XCTAssertEqual(new.ownerID, "profile-two")
        XCTAssertEqual(new.fraction, 1)
    }
    func testPlaybackPreferenceValidation() {
        XCTAssertEqual(NativePlayerPreferences.validSpeed(0), 1)
        XCTAssertEqual(NativePlayerPreferences.validSpeed(1.5), 1.5)
        XCTAssertEqual(NativePlayerPreferences.validSeek(99), 10)
        XCTAssertEqual(NativePlayerPreferences.validSeek(30), 30)
        XCTAssertNil(NativePlayerPreferences.safeTime(.infinity))
        XCTAssertNil(NativePlayerPreferences.safeTime(-1))
        XCTAssertEqual(NativePlayerPreferences.safeTime(123), 123)
    }
    func testXMLTVProgrammeMatchingAndTimezones() throws {
        let now = try XCTUnwrap(NativeXMLTV.date("20261213120000 +0000"))
        let xml = #"<tv><programme channel="demo" start="20261213173000 +0530" stop="20261213183000 +0530"><title>A &amp; B</title></programme><programme channel="demo" start="20261213130000 +0000" stop="20261213140000 +0000"><title>Next</title></programme><programme channel="unrelated" start="20261213120000 +0000" stop="20261213130000 +0000"><title>Ignore</title></programme></tv>"#
        let programmes = try NativeXMLTV.parse(Data(xml.utf8), channelIDs: ["demo"], now: now)
        XCTAssertEqual(programmes.count, 2)
        let pair = NativeXMLTV.currentAndNext(programmes, at: now)
        XCTAssertEqual(pair.0?.title, "A & B")
        XCTAssertEqual(pair.1?.title, "Next")
        XCTAssertThrowsError(try NativeXMLTV.parse(Data("<!DOCTYPE tv><tv/>".utf8), channelIDs: ["demo"], now: now))
    }
    func testDownloadTransferStates() {
        let media = NativeMedia(mediaID: "demo", type: "movie", name: "Demo", poster: nil, description: nil)
        var item = NativeDownload(id: UUID(), media: media, videoID: "demo", status: "Paused")
        XCTAssertTrue(item.isActiveTransfer)
        XCTAssertFalse(item.canRestart)
        item.status = "Interrupted"
        XCTAssertFalse(item.isActiveTransfer)
        XCTAssertTrue(item.canRestart)
        item.status = "Ready"
        XCTAssertFalse(item.canRestart)
    }
    func testMediaServerURLsAndTokenScope() throws {
        let root = try XCTUnwrap(NativeServerURL.root("https://example.test/proxy/web/index.html", kind: .emby))
        XCTAssertEqual(root.absoluteString, "https://example.test/proxy/emby/")
        XCTAssertNil(NativeServerURL.endpoint(root, ["Items","../private"]))
        XCTAssertNil(NativeServerURL.scopedPlaybackURL("https://other.test/proxy/emby/stream", root: root, token: "secret"))
        XCTAssertNil(NativeServerURL.scopedPlaybackURL("/proxy/emby2/stream", root: root, token: "secret"))
        let url = try XCTUnwrap(NativeServerURL.scopedPlaybackURL("Videos/demo/master.m3u8?api_key=old", root: root, token: "new+token"))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.filter { $0.name == "api_key" }.count, 1)
        XCTAssertEqual(query?.first { $0.name == "api_key" }?.value, "new+token")
    }
    func testServerPlaybackTicksAndResume() throws {
        XCTAssertEqual(NativeServerPlaybackContext.ticks(12.5), 125_000_000)
        XCTAssertEqual(NativeServerPlaybackContext.ticks(.infinity), 0)
        XCTAssertEqual(NativeServerPlaybackContext.ticks(-2), 0)
        let data = Data(#"{"Id":"test","Name":"Episode","Type":"Episode","UserData":{"PlaybackPositionTicks":125000000,"Played":false}}"#.utf8)
        let item = try JSONDecoder().decode(NativeServerItem.self, from: data)
        XCTAssertEqual(item.serverResume, 12.5)
    }
    func testWatchProgressClampsAndMarksComplete() {
        let media = NativeMedia(mediaID: "demo", type: "movie", name: "Demo", poster: nil, description: nil)
        let entry = NativeWatchEntry(media: media, videoID: "demo", subtitle: nil, position: 105, duration: 100, updated: Date())
        XCTAssertEqual(entry.fraction, 1)
        XCTAssertTrue(entry.completed)
    }
}
