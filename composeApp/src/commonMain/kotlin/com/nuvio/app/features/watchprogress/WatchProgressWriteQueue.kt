package com.nuvio.app.features.watchprogress

/** Every operation is made under the repository's persistence lock. */
internal class WatchProgressWriteQueue<T : Any> {
    internal class Entry<T : Any>(val sequence: Long, val payload: T)

    private var lastSequence = 0L
    private val pending = mutableMapOf<Int, Entry<T>>()

    fun latest(profileId: Int): T? = pending[profileId]?.payload

    fun enqueue(profileId: Int, payload: T): Entry<T> =
        Entry(++lastSequence, payload).also { pending[profileId] = it }

    fun commitIfLatest(profileId: Int, entry: Entry<T>, write: () -> Unit): Boolean {
        if (pending[profileId] !== entry) return false
        write()
        if (pending[profileId] === entry) pending.remove(profileId)
        return true
    }

    fun flush(write: (Int, T) -> Unit) {
        pending.toList().sortedBy { it.second.sequence }.forEach { (profileId, entry) ->
            commitIfLatest(profileId, entry) { write(profileId, entry.payload) }
        }
    }

    fun clear() {
        // Keep sequence numbers increasing across account resets.
        pending.clear()
    }
}
