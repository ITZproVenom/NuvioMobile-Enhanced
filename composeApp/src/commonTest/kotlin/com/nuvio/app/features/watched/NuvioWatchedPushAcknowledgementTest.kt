package com.nuvio.app.features.watched

import com.nuvio.app.features.tracking.WatchProgressSource
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class NuvioWatchedPushAcknowledgementTest {
    @Test
    fun mixedBatchRetainsUnsupportedMarkAfterReloadWithoutResurrectingDeletedRemoteRow() = runBlocking {
        val localTv = watched("local-episode", "tv", 3_000L, 2)
        val uploadedSeries = watched("synced-episode", "series", 2_000L, 1)
        val deletedMovie = watched("remote-deleted", "movie", 1_000L)
        val dirtyKeys = setOf(localTv.key(), uploadedSeries.key())
        val before = listOf(localTv, uploadedSeries, deletedMovie)
        val requests = mutableListOf<List<WatchedItem>>()

        val pushed = pushNuvioEligibleWatchedItems(listOf(localTv, uploadedSeries)) { requests += it }
        val outcome = WatchedPushOutcome(nuvioPushedItems = pushed)
        assertEquals(listOf(listOf(uploadedSeries)), requests)
        assertTrue(shouldAcknowledgeNuvioWatchedPush(WatchProgressSource.NUVIO_SYNC, outcome))
        assertFalse(shouldAcknowledgeNuvioWatchedPush(WatchProgressSource.TRAKT, outcome))

        val afterAck = acknowledgeSuccessfulWatchedPush(
            currentItems = before.associateBy { it.key() },
            dirtyKeys = dirtyKeys,
            pushedItems = outcome.nuvioPushedItems,
        )
        val restored = Json.decodeFromString<StoredWatchedPayload>(
            Json.encodeToString(StoredWatchedPayload(items = before, dirtyWatchedKeys = afterAck)),
        )
        val merged = mergeWatchedSnapshot(
            serverItems = listOf(uploadedSeries),
            localItems = restored.items,
            dirtyKeys = restored.dirtyWatchedKeys,
        )
        assertEquals(mapOf(localTv.key() to localTv, uploadedSeries.key() to uploadedSeries), merged.items)
        assertEquals(setOf(localTv.key()), merged.dirtyKeys)
    }

    @Test
    fun unsupportedOnlyBatchDoesNotSendOrAcknowledge() = runBlocking {
        val pushed = pushNuvioEligibleWatchedItems(listOf(watched("episode", "tv", 1_000L, 1))) {
            error("An unsupported-only batch must not create a request")
        }
        assertTrue(pushed.isEmpty())
        assertFalse(shouldAcknowledgeNuvioWatchedPush(
            WatchProgressSource.NUVIO_SYNC,
            WatchedPushOutcome(nuvioPushedItems = pushed),
        ))
    }

    @Test
    fun failedEligibleRequestDoesNotReturnAcknowledgementItems() = runBlocking {
        val expected = IllegalStateException("network failure")
        val failure = assertFailsWith<IllegalStateException> {
            pushNuvioEligibleWatchedItems(listOf(watched("episode", "series", 1_000L, 1))) { throw expected }
        }
        assertEquals(expected, failure)
    }

    private fun watched(id: String, type: String, markedAt: Long, episode: Int? = null): WatchedItem =
        WatchedItem(id, type, id, season = episode?.let { 1 }, episode = episode, markedAtEpochMs = markedAt)

    private fun WatchedItem.key(): String = watchedItemKey(type, id, season, episode)
}
