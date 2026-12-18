package com.nuvio.app.features.discord

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.decodeFromJsonElement

private const val ShowPosterKey = "show_poster"
private val artworkSettingsJson = Json { ignoreUnknownKeys = true }

class BitChordTitleArtworkState internal constructor(val enabled: Boolean, val canChange: Boolean)

internal class NativeTitleArtworkPreference(
    private val loadPayload: () -> String?,
    private val savePayload: (String) -> Unit,
) {
    fun state(): BitChordTitleArtworkState = read()?.state() ?: unavailable()

    fun setEnabled(enabled: Boolean): BitChordTitleArtworkState {
        val current = read() ?: return unavailable()
        if (current.state().enabled == enabled) return current.state()
        val updated = JsonObject(current + (ShowPosterKey to JsonPrimitive(enabled)))
        if (runCatching { savePayload(updated.toString()) }.isFailure) return unavailable()
        return state()
    }

    private fun read(): JsonObject? = runCatching {
        val payload = loadPayload() ?: return@runCatching JsonObject(emptyMap())
        val settings = artworkSettingsJson.parseToJsonElement(payload) as? JsonObject ?: return@runCatching null
        if (ShowPosterKey in settings) {
            val flag = settings[ShowPosterKey] as? JsonPrimitive ?: return@runCatching null
            if (flag.isString || flag.booleanOrNull == null) return@runCatching null
        }
        // Retain the previous typed-settings validity gate, but write the original JSON
        // object so other values (including unknown future fields) survive unchanged.
        artworkSettingsJson.decodeFromJsonElement<DiscordRpcSettings>(settings)
        settings
    }.getOrNull()

    private fun JsonObject.state(): BitChordTitleArtworkState =
        BitChordTitleArtworkState(enabled = this[ShowPosterKey] != JsonPrimitive(false), canChange = true)

    private fun unavailable() = BitChordTitleArtworkState(enabled = false, canChange = false)
}

private val bitChordArtworkPreference = NativeTitleArtworkPreference(
    loadPayload = DiscordRpcStorage::loadSettingsPayloadForNativeArtwork,
    savePayload = DiscordRpcStorage::saveSettingsPayload,
)

fun bitChordTitleArtworkState(): BitChordTitleArtworkState = bitChordArtworkPreference.state()

fun setBitChordTitleArtworkEnabled(enabled: Boolean): BitChordTitleArtworkState =
    bitChordArtworkPreference.setEnabled(enabled)
