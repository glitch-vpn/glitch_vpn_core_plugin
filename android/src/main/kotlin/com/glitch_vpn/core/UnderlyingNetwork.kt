package com.glitch_vpn.core

import android.net.NetworkCapabilities

/**
 * Transport of the network beneath the tunnel, as the core's log names it.
 * [code] is the JNI contract with libglitchcore's UnderlyingTransport.
 *
 * A network that reports more than one of these is named as the first of
 * Wi-Fi, Ethernet and mobile data. Anything else has no name here: the log
 * must not invent one, and it must not say the network is gone.
 */
internal enum class UnderlyingTransport(val code: Int) {
    None(0),
    Wifi(1),
    Mobile(2),
    Ethernet(3),
}

/** A transport the core has no name for. [UnderlyingTransport.None] is a lost network. */
internal const val UNNAMED_TRANSPORT = -1

/** JNI contract with libglitchcore's UnderlyingNotice. */
internal enum class UnderlyingNotice(val code: Int) {
    Change(0),
    Deferred(1),
    Cancelled(2),
}

/** Arguments of nativeEngineUnderlyingNetwork. [UNNAMED_TRANSPORT] logs no name. */
internal data class UnderlyingCall(
    val transport: Int,
    val networkId: Long,
    val notice: Int,
    val reset: Boolean,
)

internal sealed class NetworkFollowEvent {
    data class Reset(val networkId: Long, val transport: UnderlyingTransport?) : NetworkFollowEvent()
    /** A change whose reset will not run. The core still logs the transport. */
    data class Change(val networkId: Long, val transport: UnderlyingTransport?) : NetworkFollowEvent()
    data class Trace(val notice: UnderlyingNotice, val networkId: Long) : NetworkFollowEvent()
    data class Lost(val networkId: Long) : NetworkFollowEvent()
}

internal fun NetworkFollowEvent.toCoreCall(): UnderlyingCall = when (this) {
    is NetworkFollowEvent.Reset -> UnderlyingCall(
        transport = transport?.code ?: UNNAMED_TRANSPORT,
        networkId = networkId,
        notice = UnderlyingNotice.Change.code,
        reset = true,
    )
    is NetworkFollowEvent.Change -> UnderlyingCall(
        transport = transport?.code ?: UNNAMED_TRANSPORT,
        networkId = networkId,
        notice = UnderlyingNotice.Change.code,
        reset = false,
    )
    is NetworkFollowEvent.Trace -> UnderlyingCall(
        transport = UNNAMED_TRANSPORT,
        networkId = networkId,
        notice = notice.code,
        reset = false,
    )
    is NetworkFollowEvent.Lost -> UnderlyingCall(
        transport = UnderlyingTransport.None.code,
        networkId = networkId,
        notice = UnderlyingNotice.Change.code,
        reset = false,
    )
}

/** A lost network is reported only when the follow cleared the default. */
internal fun lossNotice(outcome: UnderlyingNetworks?, networkId: Long): UnderlyingCall? {
    if (outcome != UnderlyingNetworks.Clear) return null
    return NetworkFollowEvent.Lost(networkId).toCoreCall()
}

/** JNI takes the flag as an int. Non-zero resets. */
internal fun UnderlyingCall.exportReset(): Int = if (reset) 1 else 0

/**
 * [has] is [NetworkCapabilities.hasTransport]. Null means the capabilities
 * could not be read. A network with none of the named transports returns
 * null as well: [UnderlyingTransport.None] is only the loss of the network.
 */
internal fun underlyingTransport(has: ((Int) -> Boolean)?): UnderlyingTransport? {
    if (has == null) return null
    return when {
        has(NetworkCapabilities.TRANSPORT_WIFI) -> UnderlyingTransport.Wifi
        has(NetworkCapabilities.TRANSPORT_ETHERNET) -> UnderlyingTransport.Ethernet
        has(NetworkCapabilities.TRANSPORT_CELLULAR) -> UnderlyingTransport.Mobile
        else -> null
    }
}
