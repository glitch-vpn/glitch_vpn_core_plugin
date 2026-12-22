package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse

internal class InterfaceDnsTest {
    @Test
    fun aBlankListIsTheTunnelResolverAndNeverAPublicOne() {
        assertEquals(listOf("198.18.0.2"), interfaceDns(null))
        assertEquals(listOf("198.18.0.2"), interfaceDns(emptyArray()))
        assertEquals(listOf("198.18.0.2"), interfaceDns(arrayOf(" ", "")))
        assertFalse(interfaceDns(null).any { it == "1.1.1.1" || it == "1.0.0.1" })
    }

    @Test
    fun preservesTheResolverSelectedForTheInterface() {
        assertEquals(listOf("198.18.0.2"), interfaceDns(arrayOf("198.18.0.2")))
        assertEquals(listOf("fdfe:dcba:9876::2"), interfaceDns(arrayOf("fdfe:dcba:9876::2")))
    }
}
