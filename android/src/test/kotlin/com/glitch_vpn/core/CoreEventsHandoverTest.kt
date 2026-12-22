package com.glitch_vpn.core

import android.app.Activity
import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import org.mockito.Mockito
import org.mockito.Mockito.mock

/** The plugin's side of [CoreListener]: which of its callbacks move the core's events. */
internal class CoreEventsHandoverTest {
    private val sent = mutableListOf<Long>()
    private val engines = mutableListOf<Engine>()
    private val send = GlitchVpnCorePlugin.sendCoreEventsTo

    private inner class Engine(private val port: Long) {
        val plugin = GlitchVpnCorePlugin()
        private val binding = mock(FlutterPlugin.FlutterPluginBinding::class.java).also {
            Mockito.`when`(it.applicationContext).thenReturn(mock(Context::class.java))
            Mockito.`when`(it.binaryMessenger).thenReturn(mock(BinaryMessenger::class.java))
        }

        init {
            plugin.onAttachedToEngine(binding)
            engines += this
        }

        fun show() {
            val activity = mock(ActivityPluginBinding::class.java)
            Mockito.`when`(activity.activity).thenReturn(mock(Activity::class.java))
            plugin.onAttachedToActivity(activity)
        }

        fun offer() {
            val result = mock(MethodChannel.Result::class.java)
            plugin.onMethodCall(MethodCall("offerCorePort", port), result)
            Mockito.verify(result).success(null)
        }

        fun destroy() {
            engines -= this
            plugin.onDetachedFromEngine(binding)
        }
    }

    @BeforeTest
    fun record() {
        GlitchVpnCorePlugin.sendCoreEventsTo = { sent += it }
    }

    @AfterTest
    fun close() {
        engines.toList().forEach { it.destroy() }
        GlitchVpnCorePlugin.sendCoreEventsTo = send
    }

    @Test
    fun anOfferIsAnsweredWhoeverHears() {
        Engine(1).apply { show(); offer() }
        Engine(2).offer()
        assertEquals(listOf(1L), sent)
    }

    @Test
    fun aDestroyedInterfaceHandsTheEventsBackAtOnce() {
        Engine(1).offer()
        val shown = Engine(2).apply { show(); offer() }
        shown.destroy()
        assertEquals(listOf(1L, 2L, 1L), sent)
    }

    @Test
    fun anEngineThatIsShownAfterItsOfferTakesTheEvents() {
        val warmed = Engine(1).apply { offer() }
        Engine(2).offer()
        warmed.show()
        assertEquals(listOf(1L, 2L, 1L), sent)
    }

    // Row 14, and row 11 with the activity gone from the one that hears.
    @Test
    fun theInterfaceHearsWithoutItsActivityUntilItsSuccessorHasAPort() {
        val shown = Engine(1).apply { show(); offer() }
        Engine(2).offer()
        shown.plugin.onDetachedFromActivity()
        val successor = Engine(3).apply { show() }
        Engine(4).offer()
        assertEquals(listOf(1L), sent)
        successor.offer()
        assertEquals(listOf(1L, 3L), sent)
    }
}
