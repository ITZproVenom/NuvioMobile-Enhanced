import XCTest
@testable import NativeNuvio

final class NativeModelTests: XCTestCase {
    func testProfileKeysKeepDefaultDataAndSeparateOtherProfiles() {
        XCTAssertEqual(NativeProfileStorage.key("native.saved", id: "default"), "native.saved")
        XCTAssertNotEqual(NativeProfileStorage.key("native.saved", id: "one"), NativeProfileStorage.key("native.saved", id: "two"))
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
    func testWatchProgressClampsAndMarksComplete() {
        let media = NativeMedia(mediaID: "demo", type: "movie", name: "Demo", poster: nil, description: nil)
        let entry = NativeWatchEntry(media: media, videoID: "demo", subtitle: nil, position: 105, duration: 100, updated: Date())
        XCTAssertEqual(entry.fraction, 1)
        XCTAssertTrue(entry.completed)
    }
}
