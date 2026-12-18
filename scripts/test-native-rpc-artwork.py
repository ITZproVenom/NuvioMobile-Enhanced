#!/usr/bin/env python3
"""Run the production asset resolver and Codable models offline on the macOS QA runner."""
from pathlib import Path
import subprocess
import tempfile

source = Path("iosApp/iosApp/BitChord/NativeRPC.swift").read_text()
payload = Path("iosApp/iosApp/BitChord/DiscordGatewayPayloads.swift").read_text()
bridge = Path("composeApp/src/commonMain/kotlin/com/nuvio/app/features/discord/DiscordRpcRepository.kt").read_text()
host = Path("iosApp/iosApp/BitChord/NuvioBitChordHost.swift").read_text()
region_start = source.index("    static let artworkAppID")
region_end = source.index("    @Published private(set) var artworkStatus", region_start)
resolver = source[region_start:region_end].replace(
    "private static func activityArtwork", "static func activityArtwork", 1
)

# These are wiring checks, not live-network or device privacy tests.
assert "var selected = Self.activityArtwork(for: title, candidates: artworkCandidates)" in source and "assets: selected" in source
assert "assets: Self.brandAssets" in source
bridge_start = bridge.index("    fun updatePlayback(info: DiscordPlaybackInfo)")
assert bridge.index("isBitChordHostPrivateViewing()", bridge_start) < bridge.index('put("artworkCandidates"', bridge_start)
assert 'if (bitChordTitleArtworkState().enabled)' in bridge
assert "item.artworkCandidates ?? []" in host
assert host.index("guard !BitChordMenuEntryKt.isBitChordHostPrivateViewing()") < host.index("NativeRPC.shared.update(")

fixtures = r"""
let movie = "https://image.tmdb.org/t/p/w500/pB8BM7pdSp6B6Ih7QZ4DrQ3PmJK.jpg"
let series = "https://image.tmdb.org/t/p/w500/1XS1oqL89opfnbLl8WnZY1O1uJx.jpg"
let imdb = "https://images.metahub.space/poster/medium/tt0133093/img"
let caseVariant = movie.replacingOccurrences(of: "image.tmdb.org", with: "IMAGE.TMDB.ORG")
let rejected = [
    movie.replacingOccurrences(of: "https:", with: "http:"),
    movie.replacingOccurrences(of: "image.tmdb.org", with: "image.tmdb.org.example.com"),
    movie.replacingOccurrences(of: "image.tmdb.org", with: "image%2etmdb.org"),
    movie.replacingOccurrences(of: "image.tmdb.org", with: "username@image.tmdb.org"),
    movie.replacingOccurrences(of: "image.tmdb.org", with: "image.tmdb.org:443"),
    movie.replacingOccurrences(of: "image.tmdb.org", with: "127.0.0.1"),
    movie.replacingOccurrences(of: "/w500/", with: "/w500/../"),
    movie.replacingOccurrences(of: "/w500/", with: "/w500/%2F"),
    movie.replacingOccurrences(of: "/w500/", with: "/w500/%5C"),
    movie.replacingOccurrences(of: "/w500/", with: "/w500/%40"),
    movie.replacingOccurrences(of: "/w500/", with: "/w500/%3F"),
    movie.replacingOccurrences(of: "/w500/", with: "/w500/%252F"),
    movie.replacingOccurrences(of: ".jpg", with: ".m3u8"),
    movie + "?", movie + "#", movie + "?key=fixture",
    movie + "\n",
    imdb.replacingOccurrences(of: "tt0133093", with: "0133093"),
]
func assets(_ urls: [String]) -> DiscordAssets {
    ArtworkFixture.activityArtwork(for: "Title", candidates: urls)
}
let fallback = assets([])
precondition(fallback.largeText == "Nuvio")
precondition(fallback.largeImage?.hasSuffix("/app-icon-1024.png") == true)
for url in rejected { precondition(assets([url]) == fallback, "Unexpectedly accepted invalid URL") }
precondition(assets([movie, series]).largeImage == movie)
precondition(assets([series]).largeImage == series)
precondition(assets(rejected + [movie]).largeImage == movie)
precondition(assets([imdb]).largeImage == imdb)
precondition(assets([caseVariant]).largeImage == caseVariant)
precondition(assets([]) == fallback)
let response = try JSONSerialization.data(withJSONObject: [["external_asset_path": "external/abc/https/image.tmdb.org/t/p/w500/art.jpg"]])
let key = ArtworkFixture.mediaKey(response)
precondition(key == "mp:external/abc/https/image.tmdb.org/t/p/w500/art.jpg")
precondition(ArtworkFixture.mediaKey(Data("[]".utf8)) == nil)
var selected = assets([series])
selected.largeImage = key
let activity = DiscordActivity(name: "Nuvio", assets: selected, applicationId: ArtworkFixture.artworkAppID)
let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(activity)) as! [String: Any]
let jsonAssets = object["assets"] as! [String: String]
precondition(jsonAssets["large_image"] == key && jsonAssets["large_text"] == "Title")
precondition(object["application_id"] as? String == ArtworkFixture.artworkAppID)
let frame = try DiscordGatewayFrames.presenceUpdate(DiscordPresence(activities: [activity]))
let wire = try JSONSerialization.jsonObject(with: Data(frame.utf8)) as! [String: Any]
let body = wire["d"] as! [String: Any]
let first = (body["activities"] as! [[String:Any]])[0]
precondition((first["assets"] as! [String:String])["large_image"] == key)
precondition(first["application_id"] as? String == ArtworkFixture.artworkAppID)
print("Offline native activity artwork checks passed.")
"""
with tempfile.TemporaryDirectory() as directory:
    script = Path(directory) / "Artwork.swift"
    script.write_text(payload + "\nenum ArtworkFixture {\n" + resolver + "}\n" + fixtures)
    subprocess.run(["xcrun", "--sdk", "macosx", "swift", str(script)], check=True)
