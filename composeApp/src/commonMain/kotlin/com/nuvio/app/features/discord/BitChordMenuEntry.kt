package com.nuvio.app.features.discord

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

// A separate UI entry point. Registering or opening it never starts activity sharing.
private val bitChordMenuOpener = MutableStateFlow<(() -> Unit)?>(null)
private val _bitChordMenuAvailable = MutableStateFlow(false)
internal val bitChordMenuAvailable: StateFlow<Boolean> = _bitChordMenuAvailable.asStateFlow()

fun registerBitChordMenuOpener(opener: (() -> Unit)?) {
    bitChordMenuOpener.value = opener
    _bitChordMenuAvailable.value = opener != null
}

internal fun openBitChordMenu() {
    bitChordMenuOpener.value?.invoke()
}
