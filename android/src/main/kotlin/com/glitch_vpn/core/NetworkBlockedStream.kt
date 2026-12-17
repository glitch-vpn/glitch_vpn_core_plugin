package com.glitch_vpn.core

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

internal class NetworkBlockedStream(context: Context) : EventChannel.StreamHandler {
    private val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    private var callback: ConnectivityManager.NetworkCallback? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || connectivity == null) {
            events.success(false)
            return
        }
        val state = NetworkBlockedState<Network> { events.success(it) }
        val listener = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (callback === this) state.available(network)
            }

            override fun onBlockedStatusChanged(network: Network, blocked: Boolean) {
                if (callback === this) state.blockedStatusChanged(network, blocked)
            }

            override fun onLost(network: Network) {
                if (callback === this) state.lost(network)
            }
        }
        callback = listener
        try {
            connectivity.registerDefaultNetworkCallback(listener, Handler(Looper.getMainLooper()))
        } catch (e: RuntimeException) {
            callback = null
            events.error("NETWORK_BLOCKED_LISTEN_FAILED", e.javaClass.simpleName, null)
        }
    }

    override fun onCancel(arguments: Any?) {
        val previous = callback ?: return
        callback = null
        connectivity?.unregisterNetworkCallback(previous)
    }
}
