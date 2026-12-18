package com.nuvio.app.features.discord

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class NativeTitleArtworkPreferenceTest {
    @Test
    fun legacyOptOutRemainsOffUntilExplicitlyRestored() {
        val original = """{"show_poster":false,"hide_on_pause":true,"future":{"mode":[1,"two",null]}}"""
        val store = Store(original)
        assertFalse(store.preference.state().enabled)
        assertTrue(store.preference.state().canChange)
        assertEquals(0, store.writes)

        assertTrue(store.preference.setEnabled(true).enabled)
        val updated = Json.parseToJsonElement(store.payload!!).jsonObject
        assertEquals(JsonPrimitive(true), updated["show_poster"])
        assertEquals(Json.parseToJsonElement(original).jsonObject - "show_poster", updated - "show_poster")
        assertEquals(1, store.writes)
        assertTrue(store.preference.state().enabled)
    }

    @Test
    fun defaultsOnAndCreatesOnlyFlagAfterExplicitOptOut() {
        for (initial in listOf(null, """{"enabled":false}""")) {
            val store = Store(initial)
            assertTrue(store.preference.state().enabled)
            assertTrue(store.preference.setEnabled(true).enabled)
            assertEquals(0, store.writes)
            assertFalse(store.preference.setEnabled(false).enabled)
            assertEquals(1, store.writes)
            val expected = if (initial == null) """{"show_poster":false}""" else """{"enabled":false,"show_poster":false}"""
            assertEquals(Json.parseToJsonElement(expected), Json.parseToJsonElement(store.payload!!))
        }
    }

    @Test
    fun malformedValuesStayOffAndCannotBeOverwritten() {
        val malformed = listOf(
            "", "{broken", "null", "[]",
            """{"show_poster":"false"}""", """{"show_poster":null}""",
            """{"show_poster":1}""", """{"show_poster":{},"extra":1}""",
            """{"enabled":{},"show_poster":true}""",
        )
        for (original in malformed) {
            val store = Store(original)
            val state = store.preference.state()
            assertFalse(state.enabled, original)
            assertFalse(state.canChange, original)
            assertFalse(store.preference.setEnabled(true).canChange, original)
            assertFalse(store.preference.setEnabled(false).canChange, original)
            assertEquals(original, store.payload)
            assertEquals(0, store.writes)
        }
    }

    @Test
    fun setterUsesFreshPayloadAndPreservesNewerUnrelatedValues() {
        val store = Store("""{"show_poster":false,"hide_on_pause":false}""")
        assertFalse(store.preference.state().enabled)
        store.payload = """{"show_poster":false,"hide_on_pause":true,"future":"new"}"""
        assertTrue(store.preference.setEnabled(true).enabled)
        val expected = """{"show_poster":true,"hide_on_pause":true,"future":"new"}"""
        assertEquals(Json.parseToJsonElement(expected), Json.parseToJsonElement(store.payload!!))
    }

    @Test
    fun storageFailuresFailClosedWithoutPretendingToChange() {
        val unreadable = NativeTitleArtworkPreference(
            loadPayload = { error("read failed") },
            savePayload = { error("must not write") },
        )
        assertFalse(unreadable.state().canChange)
        assertFalse(unreadable.setEnabled(true).enabled)

        val unwritable = NativeTitleArtworkPreference(
            loadPayload = { """{"show_poster":false}""" },
            savePayload = { error("write failed") },
        )
        val result = unwritable.setEnabled(true)
        assertFalse(result.enabled)
        assertFalse(result.canChange)
        assertFalse(unwritable.state().enabled)
    }

    private class Store(var payload: String?) {
        var writes = 0
        val preference = NativeTitleArtworkPreference(
            loadPayload = { payload },
            savePayload = { payload = it; writes += 1 },
        )
    }
}
