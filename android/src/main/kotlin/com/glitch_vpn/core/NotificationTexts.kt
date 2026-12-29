package com.glitch_vpn.core

import android.os.Bundle

internal data class NotificationCaption(val title: String, val content: String)

internal fun NotificationTexts?.caption(
    phase: SessionPhase,
    switching: Boolean,
    country: String,
    neutralName: String?,
    appLabel: () -> String,
): NotificationCaption {
    val switchingLine = this?.switching?.takeIf { switching }
    val state = when (phase) {
        SessionPhase.Idle -> ""
        SessionPhase.Connecting -> switchingLine ?: this?.connecting.orEmpty()
        SessionPhase.LinkLost -> switchingLine ?: this?.reconnecting.orEmpty()
        SessionPhase.Disconnecting -> this?.disconnecting.orEmpty()
        SessionPhase.Connected -> switchingLine ?: this?.connected.orEmpty()
    }
    val showCountry = phase == SessionPhase.Connected && switchingLine == null && country.isNotBlank()
    val title = this?.title?.ifBlank { null }
    // A proxy supplies its mode and address as the title and no connected text.
    if (neutralName != null && (title == null || !this?.connected.isNullOrBlank())) {
        return NotificationCaption(state.ifBlank { neutralName }, if (showCountry) country else "")
    }
    return NotificationCaption(title ?: appLabel(), if (showCountry) country else state)
}

/** The notification's words, in the app's language; see VpnNotificationTexts in Dart. */
internal data class NotificationTexts(
    val title: String,
    val channel: String,
    val connecting: String,
    val reconnecting: String,
    val switching: String?,
    val connected: String,
    val disconnecting: String,
    val disconnectAction: String,
    /** The traffic line's units, from bytes up to terabytes. */
    val byteUnits: List<String>,
) {
    fun toBundle(): Bundle = Bundle().apply {
        putString(KEY_TITLE, title)
        putString(KEY_CHANNEL, channel)
        putString(KEY_CONNECTING, connecting)
        putString(KEY_RECONNECTING, reconnecting)
        putString(KEY_SWITCHING, switching)
        putString(KEY_CONNECTED, connected)
        putString(KEY_DISCONNECTING, disconnecting)
        putString(KEY_DISCONNECT_ACTION, disconnectAction)
        KEYS_BYTE_UNITS.zip(byteUnits).forEach { (key, unit) -> putString(key, unit) }
    }

    companion object {
        private const val KEY_TITLE = "title"
        private const val KEY_CHANNEL = "channel"
        private const val KEY_CONNECTING = "connecting"
        private const val KEY_RECONNECTING = "reconnecting"
        private const val KEY_SWITCHING = "switching"
        private const val KEY_CONNECTED = "connected"
        private const val KEY_DISCONNECTING = "disconnecting"
        private const val KEY_DISCONNECT_ACTION = "disconnectAction"
        private val KEYS_BYTE_UNITS = listOf("bytes", "kilobytes", "megabytes", "gigabytes", "terabytes")

        /** Null unless every required text is present. */
        fun fromMap(map: Map<*, *>?): NotificationTexts? {
            if (map == null) return null
            fun text(key: String) = map[key] as? String
            val connecting = text(KEY_CONNECTING) ?: return null
            return NotificationTexts(
                title = text(KEY_TITLE) ?: return null,
                channel = text(KEY_CHANNEL) ?: return null,
                connecting = connecting,
                reconnecting = text(KEY_RECONNECTING)?.ifBlank { connecting } ?: connecting,
                switching = text(KEY_SWITCHING)?.takeIf { it.isNotBlank() },
                connected = text(KEY_CONNECTED) ?: return null,
                disconnecting = text(KEY_DISCONNECTING) ?: return null,
                disconnectAction = text(KEY_DISCONNECT_ACTION) ?: return null,
                byteUnits = KEYS_BYTE_UNITS.map { text(it) ?: return null },
            )
        }

        fun fromBundle(bundle: Bundle?): NotificationTexts? {
            if (bundle == null) return null
            return fromMap(bundle.keySet().associateWith { bundle.getString(it) })
        }
    }
}
