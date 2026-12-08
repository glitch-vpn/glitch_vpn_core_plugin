package com.glitch_vpn.core

import android.net.NetworkCapabilities
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class UnderlyingNetworkTest {
    @Test
    fun mapsTheNamedTransports() {
        assertEquals(UnderlyingTransport.Wifi, underlyingTransport { it == NetworkCapabilities.TRANSPORT_WIFI })
        assertEquals(UnderlyingTransport.Ethernet, underlyingTransport { it == NetworkCapabilities.TRANSPORT_ETHERNET })
        assertEquals(UnderlyingTransport.Mobile, underlyingTransport { it == NetworkCapabilities.TRANSPORT_CELLULAR })
        assertNull(underlyingTransport { false })
        assertNull(underlyingTransport(null))
    }

    @Test
    fun wifiThenEthernetThenMobile() {
        val all = underlyingTransport {
            it == NetworkCapabilities.TRANSPORT_WIFI ||
                it == NetworkCapabilities.TRANSPORT_ETHERNET ||
                it == NetworkCapabilities.TRANSPORT_CELLULAR
        }
        assertEquals(UnderlyingTransport.Wifi, all)
        val wired = underlyingTransport {
            it == NetworkCapabilities.TRANSPORT_ETHERNET || it == NetworkCapabilities.TRANSPORT_CELLULAR
        }
        assertEquals(UnderlyingTransport.Ethernet, wired)
    }

    @Test
    fun anUnrecognizedTransportHasNoName() {
        assertNull(underlyingTransport { it == NetworkCapabilities.TRANSPORT_BLUETOOTH })
    }

    @Test
    fun codesMatchTheCore() {
        assertEquals(0, UnderlyingTransport.None.code)
        assertEquals(1, UnderlyingTransport.Wifi.code)
        assertEquals(2, UnderlyingTransport.Mobile.code)
        assertEquals(3, UnderlyingTransport.Ethernet.code)
        assertEquals(0, UnderlyingNotice.Change.code)
        assertEquals(1, UnderlyingNotice.Deferred.code)
        assertEquals(2, UnderlyingNotice.Cancelled.code)
    }

    @Test
    fun aResetCallNamesTheTransportAndResets() {
        val call = NetworkFollowEvent.Reset(42L, UnderlyingTransport.Wifi).toCoreCall()
        assertEquals(UnderlyingCall(1, 42L, UnderlyingNotice.Change.code, true), call)
        assertEquals(1, call.exportReset())
    }

    @Test
    fun aChangeCallNamesTheTransportAndDoesNotReset() {
        val call = NetworkFollowEvent.Change(42L, UnderlyingTransport.Wifi).toCoreCall()
        assertEquals(UnderlyingCall(UnderlyingTransport.Wifi.code, 42L, UnderlyingNotice.Change.code, false), call)
        assertFalse(call.reset)
        assertEquals(0, call.exportReset())
    }

    @Test
    fun aChangeWithoutATransportNamesNone() {
        val call = NetworkFollowEvent.Change(42L, null).toCoreCall()
        assertEquals(UNNAMED_TRANSPORT, call.transport)
        assertEquals(UnderlyingNotice.Change.code, call.notice)
        assertFalse(call.reset)
        assertEquals(0, call.exportReset())
    }

    @Test
    fun lossNoticeOnlyWhenTheFollowCleared() {
        assertNull(lossNotice(null, 7L))
        assertNull(lossNotice(UnderlyingNetworks.Keep, 7L))
        assertNull(lossNotice(UnderlyingNetworks.Set, 7L))
        val call = lossNotice(UnderlyingNetworks.Clear, 7L)
        assertEquals(NetworkFollowEvent.Lost(7L).toCoreCall(), call)
        assertEquals(0, call!!.exportReset())
    }

    @Test
    fun missingCapabilitiesResetWithoutAName() {
        val call = NetworkFollowEvent.Reset(42L, null).toCoreCall()
        assertEquals(UNNAMED_TRANSPORT, call.transport)
        assertEquals(42L, call.networkId)
        assertTrue(call.reset)
        assertEquals(UnderlyingNotice.Change.code, call.notice)
    }

    @Test
    fun aLossIsNoneAndDoesNotReset() {
        val call = NetworkFollowEvent.Lost(7L).toCoreCall()
        assertEquals(UnderlyingCall(UnderlyingTransport.None.code, 7L, UnderlyingNotice.Change.code, false), call)
    }

    @Test
    fun aDeferredTraceDoesNotReset() {
        val call = NetworkFollowEvent.Trace(UnderlyingNotice.Deferred, 11L).toCoreCall()
        assertEquals(UnderlyingCall(UNNAMED_TRANSPORT, 11L, UnderlyingNotice.Deferred.code, false), call)
        assertFalse(call.reset)
    }

    @Test
    fun aCancelledTraceDoesNotReset() {
        val call = NetworkFollowEvent.Trace(UnderlyingNotice.Cancelled, 12L).toCoreCall()
        assertEquals(UnderlyingCall(UNNAMED_TRANSPORT, 12L, UnderlyingNotice.Cancelled.code, false), call)
    }
}
