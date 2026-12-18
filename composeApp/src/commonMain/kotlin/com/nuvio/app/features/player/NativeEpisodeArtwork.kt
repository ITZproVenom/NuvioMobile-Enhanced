package com.nuvio.app.features.player

import com.nuvio.app.features.details.MetaVideo

// Limit the new episode lane to the same unsigned public TMDB image paths accepted by
// NativeRPC. The existing Swift allowlist remains the final gate for every candidate.
private val nativeEpisodeImage = Regex(
    """(?i:https://image\.tmdb\.org)/t/p/(original|[wh][1-9][0-9]{1,3})/[A-Za-z0-9_-]{12,80}\.(jpg|jpeg|png|webp)""",
)

internal fun selectNativeEpisodeArtwork(
    videos: List<MetaVideo>,
    seasonPosters: Map<Int, String>,
    activeVideoId: String?,
    activeSeason: Int?,
    activeEpisode: Int?,
): List<String> {
    if (activeVideoId.isNullOrBlank() || activeSeason == null || activeEpisode == null) return emptyList()
    val episode = videos.singleOrNull {
        it.id == activeVideoId && it.season == activeSeason && it.episode == activeEpisode
    } ?: return emptyList()
    return listOfNotNull(episode.thumbnail, episode.seasonPoster, seasonPosters[activeSeason])
        .map { it.trim() }
        .filter { it.length <= 200 && nativeEpisodeImage.matches(it) }
        .distinct()
}
