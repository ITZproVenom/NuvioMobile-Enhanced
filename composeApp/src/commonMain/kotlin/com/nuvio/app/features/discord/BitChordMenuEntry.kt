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
