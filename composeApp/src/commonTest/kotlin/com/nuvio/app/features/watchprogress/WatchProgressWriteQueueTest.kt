package com.nuvio.app.features.watchprogress

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class WatchProgressWriteQueueTest {
    @Test
    fun latestSameProfileSupersedesOlderEncoding() {
        val queue = WatchProgressWriteQueue<String>()
        val old = queue.enqueue(1, "old")
        val latest = queue.enqueue(1, "latest")
        val writes = mutableListOf<String>()
        assertTrue(latest.sequence > old.sequence)
        assertEquals("latest", queue.latest(1))
        assertFalse(queue.commitIfLatest(1, old) { writes += old.payload })
        assertTrue(queue.commitIfLatest(1, latest) { writes += latest.payload })
        assertFalse(queue.commitIfLatest(1, old) { writes += old.payload })
        assertEquals(listOf("latest"), writes)
        assertNull(queue.latest(1))
    }

    @Test
    fun distinctProfilesCanFinishInReverseOrder() {
        val queue = WatchProgressWriteQueue<String>()
        val first = queue.enqueue(1, "profile-one")
        val second = queue.enqueue(2, "profile-two")
        val stored = mutableMapOf<Int, String>()
        assertTrue(queue.commitIfLatest(2, second) { stored[2] = second.payload })
        assertEquals("profile-one", queue.latest(1))
        assertTrue(queue.commitIfLatest(1, first) { stored[1] = first.payload })
        assertEquals(mapOf(1 to "profile-one", 2 to "profile-two"), stored)
    }

    @Test
    fun flushingOlderProfileAfterDifferentCompletionDoesNotDropItsWrite() {
        val queue = WatchProgressWriteQueue<String>()
        val first = queue.enqueue(1, "profile-one")
        val second = queue.enqueue(2, "profile-two")
        val writes = mutableListOf<Pair<Int, String>>()
        assertTrue(queue.commitIfLatest(2, second) { writes += 2 to second.payload })
        queue.flush { profileId, payload -> writes += profileId to payload }
        assertFalse(queue.commitIfLatest(1, first) { writes += 1 to first.payload })
        queue.flush { profileId, payload -> writes += profileId to payload }
        assertEquals(listOf(2 to "profile-two", 1 to "profile-one"), writes)
    }

    @Test
    fun resetInvalidatesOldJobsEvenWhenProfileIdIsReused() {
        val queue = WatchProgressWriteQueue<String>()
        val previous = queue.enqueue(1, "previous-account")
        queue.clear()
        assertNull(queue.latest(1))
        val current = queue.enqueue(1, "current-account")
        assertTrue(current.sequence > previous.sequence)
        val writes = mutableListOf<String>()
        assertFalse(queue.commitIfLatest(1, previous) { writes += previous.payload })
        assertTrue(queue.commitIfLatest(1, current) { writes += current.payload })
        assertEquals(listOf("current-account"), writes)
    }
}
