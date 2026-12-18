package com.nuvio.app.features.player

import com.nuvio.app.features.details.MetaVideo
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class NativeEpisodeArtworkTest {
    private val still = "https://image.tmdb.org/t/p/w780/CurrentStill123.jpg"
    private val seasonPoster = "https://image.tmdb.org/t/p/w500/CurrentSeason123.jpg"
    private val otherSeason = "https://image.tmdb.org/t/p/w500/DifferentSeason123.jpg"

    @Test
    fun exactEpisodeStillPrecedesSeasonArtwork() {
        assertEquals(
            listOf(still, seasonPoster),
            selectNativeEpisodeArtwork(
                listOf(episode(thumbnail = "  $still  ", seasonPoster = seasonPoster)),
                mapOf(1 to seasonPoster, 2 to otherSeason),
                "show:1:2", 1, 2,
            ),
        )
    }

    @Test
    fun requiresUnambiguousIdSeasonAndEpisode() {
        val current = episode(thumbnail = still)
        val available = mapOf(1 to seasonPoster)
        assertTrue(selectNativeEpisodeArtwork(listOf(current), available, null, 1, 2).isEmpty())
        assertTrue(selectNativeEpisodeArtwork(listOf(current), available, "other:1:2", 1, 2).isEmpty())
        assertTrue(selectNativeEpisodeArtwork(listOf(current), available, "show:1:2", 2, 2).isEmpty())
        assertTrue(selectNativeEpisodeArtwork(listOf(current), available, "show:1:2", 1, 3).isEmpty())
        assertTrue(selectNativeEpisodeArtwork(listOf(current, current), available, "show:1:2", 1, 2).isEmpty())
    }

    @Test
    fun rejectsPrivateOrUnsupportedUrlsBeforeUsingSafeSeasonFallback() {
        val rejected = listOf(
            "https://private.example.com/t/p/w780/CurrentStill123.jpg",
            "https://image.tmdb.org/t/p/w780/CurrentStill123.jpg?private=1",
            "https://user@image.tmdb.org/t/p/w780/CurrentStill123.jpg",
            "https://image.tmdb.org/t/p/w780/CurrentStill123.jpg#private",
            "https://image.tmdb.org/t/p/w780/CurrentStill123.m3u8",
        )
        rejected.forEach { candidate ->
            assertEquals(
                listOf(seasonPoster),
                selectNativeEpisodeArtwork(
                    listOf(episode(thumbnail = candidate, seasonPoster = candidate)),
                    mapOf(1 to seasonPoster), "show:1:2", 1, 2,
                ),
            )
        }
    }

    @Test
    fun missingEpisodeArtDoesNotInventAnImageOrUseAnotherSeason() {
        assertTrue(
            selectNativeEpisodeArtwork(
                listOf(episode()), mapOf(2 to otherSeason), "show:1:2", 1, 2,
            ).isEmpty(),
        )
    }

    private fun episode(thumbnail: String? = null, seasonPoster: String? = null) = MetaVideo(
        id = "show:1:2",
        title = "Episode two",
        thumbnail = thumbnail,
        seasonPoster = seasonPoster,
        season = 1,
        episode = 2,
    )
}
