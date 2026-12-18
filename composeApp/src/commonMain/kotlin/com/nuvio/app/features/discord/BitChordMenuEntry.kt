package com.nuvio.app.features.discord

import com.nuvio.app.features.player.PlayerSettingsRepository
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

private val bitChordMenuOpener = MutableStateFlow<(() -> Unit)?>(null)
private val bitChordPlaybackListener = MutableStateFlow<((String?) -> Unit)?>(null)
private val _bitChordMenuAvailable = MutableStateFlow(false)
internal val bitChordMenuAvailable: StateFlow<Boolean> = _bitChordMenuAvailable.asStateFlow()

fun registerBitChordMenuOpener(opener: (() -> Unit)?) {
    bitChordMenuOpener.value = opener
    _bitChordMenuAvailable.value = opener != null
}

fun registerBitChordPlaybackListener(listener: ((String?) -> Unit)?) {
    bitChordPlaybackListener.value = listener
    DiscordRpcRepository.stopLegacyTransportForBitChord()
}

fun isBitChordHostPrivateViewing(): Boolean =
    PlayerSettingsRepository.uiState.value.privateViewingEnabled

internal fun openBitChordMenu() {
    bitChordMenuOpener.value?.invoke()
}

internal fun useNativeBitChord(): Boolean = bitChordPlaybackListener.value != null

internal fun notifyNativeBitChord(payload: String?) {
    bitChordPlaybackListener.value?.invoke(payload)
}

// Look up only an explicitly opened detail page. Never use search or list state.
fun bitChordDetailPoster(route: com.nuvio.app.navigation.DetailRoute): String? {
    if (isBitChordHostPrivateViewing() || !bitChordTitleArtworkState().enabled) return null
    val meta = com.nuvio.app.features.details.MetaDetailsRepository.peek(route.type, route.id)
    val imdb = listOfNotNull(meta?.imdbId, route.id).firstOrNull { it.matches(Regex("tt[0-9]{7,12}")) }
    return meta?.poster?.takeIf { it.startsWith("https://image.tmdb.org/t/p/") }
        ?: imdb?.let { DiscordRpcConfig.metahubPosterUrl(it) }
        ?: meta?.poster
}

fun bitChordDetailName(route: com.nuvio.app.navigation.DetailRoute): String? =
    com.nuvio.app.features.details.MetaDetailsRepository.peek(route.type, route.id)?.name ?: route.title
