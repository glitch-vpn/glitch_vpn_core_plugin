package com.glitch_vpn.core

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.SystemClock
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import org.mockito.Mockito
import org.mockito.Mockito.mock

internal class VpnConsentRequestTest {
    /** One engine's plugin, and the activities it is attached to one after another. */
    private class Engine(context: Context) {
        val plugin = GlitchVpnCorePlugin()
        private val binding = mock(FlutterPlugin.FlutterPluginBinding::class.java).also {
            Mockito.`when`(it.applicationContext).thenReturn(context)
            Mockito.`when`(it.binaryMessenger).thenReturn(mock(BinaryMessenger::class.java))
        }

        init {
            plugin.onAttachedToEngine(binding)
        }

        fun show(activity: Screen) = plugin.onAttachedToActivity(activity.binding)

        fun destroy() = plugin.onDetachedFromEngine(binding)

        fun ask(): Answer = Answer().also {
            plugin.onMethodCall(MethodCall("requestVpnPermission", null), it)
        }

        fun connect(): Answer = Answer().also {
            plugin.onMethodCall(MethodCall("prepareTunnel", mapOf("notification" to notificationTexts)), it)
        }
    }

    private class Screen {
        val dialogs = mutableListOf<Int>()
        private val listeners = mutableListOf<PluginRegistry.ActivityResultListener>()
        private val activity = mock(Activity::class.java) { call ->
            if (call.method.name == "startActivityForResult") dialogs += call.getArgument<Int>(1)
            null
        }
        val binding: ActivityPluginBinding = mock(ActivityPluginBinding::class.java) { call ->
            when (call.method.name) {
                "getActivity" -> activity
                "addActivityResultListener" -> { listeners += call.getArgument<PluginRegistry.ActivityResultListener>(0); null }
                else -> null
            }
        }

        fun finishDialog(requestCode: Int, resultCode: Int) =
            listeners.forEach { it.onActivityResult(requestCode, resultCode, null) }
    }

    private class Answer : MethodChannel.Result {
        val given = mutableListOf<Any?>()
        override fun success(result: Any?) { given += result }
        override fun error(code: String, message: String?, details: Any?) { given += code }
        override fun notImplemented() { given += "notImplemented" }
    }

    private companion object {
        val notificationTexts = listOf(
            "title", "channel", "connecting", "connected", "disconnecting", "disconnectAction",
            "bytes", "kilobytes", "megabytes", "gigabytes", "terabytes",
        ).associateWith { it }
    }

    private val consent = Mockito.mockStatic(VpnService::class.java)
    private val clock = Mockito.mockStatic(SystemClock::class.java)
    private var now = 60_000L
    private val engines = mutableListOf<Engine>()

    private val servicesStarted = mutableListOf<Intent>()
    private val context = mock(Context::class.java) { call ->
        if (call.method.name == "startService") servicesStarted += call.getArgument<Intent>(0)
        null
    }

    private fun engine() = Engine(context).also { engines += it }

    @BeforeTest
    fun theConsentIsMissing() {
        clock.`when`<Long> { SystemClock.elapsedRealtime() }.thenAnswer { now }
        consent.`when`<Intent> { VpnService.prepare(Mockito.any()) }.thenReturn(mock(Intent::class.java))
    }

    @AfterTest
    fun close() {
        engines.forEach {
            it.plugin.onDetachedFromActivity()
            it.destroy()
        }
        consent.close()
        clock.close()
    }

    @Test
    fun anActivityThatClosesOverItsDialogLeavesTheNextOneFreeToAsk() {
        val closed = engine()
        closed.show(Screen())
        val first = closed.ask()
        closed.plugin.onDetachedFromActivity()
        assertEquals(listOf<Any?>("refused"), first.given)
        closed.destroy()

        val reopened = engine()
        val screen = Screen()
        reopened.show(screen)
        val second = reopened.ask()
        assertEquals(1, screen.dialogs.size)
        screen.finishDialog(screen.dialogs.single(), Activity.RESULT_OK)
        assertEquals(listOf<Any?>("granted"), second.given)
        assertEquals(1, first.given.size)
    }

    @Test
    fun aRecreatedActivityReceivesTheAnswerOnTheSameEngine() {
        val engine = engine()
        val before = Screen()
        engine.show(before)
        val asked = engine.ask()
        engine.plugin.onDetachedFromActivityForConfigChanges()
        val after = Screen()
        engine.plugin.onReattachedToActivityForConfigChanges(after.binding)
        assertEquals(emptyList(), asked.given)

        after.finishDialog(before.dialogs.single(), Activity.RESULT_OK)
        assertEquals(listOf<Any?>("granted"), asked.given)
    }

    @Test
    fun aDialogThatOutlivedItsEngineAnswersNobody() {
        val engine = engine()
        val before = Screen()
        engine.show(before)
        val connecting = engine.connect()
        engine.plugin.onDetachedFromActivityForConfigChanges()
        engine.destroy()
        assertEquals(listOf<Any?>("NO_ACTIVITY"), connecting.given)

        val recreated = engine()
        val after = Screen()
        recreated.show(after)
        after.finishDialog(before.dialogs.single(), Activity.RESULT_OK)
        assertEquals(1, connecting.given.size)

        recreated.ask()
        assertEquals(1, after.dialogs.size)
    }

    @Test
    fun anActivityDestroyedAfterItsSuccessorOpenedTakesOnlyItsOwnRequest() {
        val old = engine()
        old.show(Screen())
        val abandoned = old.ask()
        val new = engine()
        val screen = Screen()
        new.show(screen)
        val current = new.ask()

        old.plugin.onDetachedFromActivity()
        old.destroy()
        assertEquals(listOf<Any?>("refused"), abandoned.given)
        assertEquals(emptyList(), current.given)

        screen.finishDialog(screen.dialogs.single(), Activity.RESULT_OK)
        assertEquals(listOf<Any?>("granted"), current.given)
        new.ask()
        assertEquals(2, screen.dialogs.size)
    }

    @Test
    fun aHeadlessEnginesRequestIsAnsweredThroughTheOpenActivity() {
        val headless = engine()
        val ui = engine()
        val screen = Screen()
        ui.show(screen)
        val asked = headless.ask()
        screen.finishDialog(screen.dialogs.single(), Activity.RESULT_OK)
        assertEquals(listOf<Any?>("granted"), asked.given)
    }

    @Test
    fun aSecondConnectIsRefusedWhileTheFirstWaitsForItsDialog() {
        val ui = engine()
        val screen = Screen()
        ui.show(screen)
        val first = engine().connect()
        now += 5_000
        val second = ui.connect()
        assertEquals(listOf<Any?>("DENIED"), second.given)
        assertEquals(emptyList(), first.given)
        assertEquals(1, screen.dialogs.size)

        screen.finishDialog(screen.dialogs.single(), Activity.RESULT_CANCELED)
        assertEquals(listOf<Any?>("DENIED"), first.given)
        assertEquals(1, second.given.size)
    }

    @Test
    fun aConnectWhoseEngineIsGoneStartsNoTunnel() {
        val ui = engine()
        val screen = Screen()
        ui.show(screen)
        val asker = engine()
        val gone = asker.connect()
        asker.destroy()
        screen.finishDialog(screen.dialogs.single(), Activity.RESULT_OK)
        assertEquals(emptyList(), gone.given)
        assertEquals(emptyList(), servicesStarted)

        val live = ui.connect()
        screen.finishDialog(screen.dialogs.last(), Activity.RESULT_OK)
        assertEquals(emptyList(), live.given)
        assertEquals(1, servicesStarted.size)
    }

    @Test
    fun anEngineWithAnActivityOfItsOwnAsksOverThatOne() {
        val first = engine()
        val firstScreen = Screen()
        first.show(firstScreen)
        val second = engine()
        val secondScreen = Screen()
        second.show(secondScreen)
        val asked = first.ask()
        assertEquals(1, firstScreen.dialogs.size)
        assertEquals(0, secondScreen.dialogs.size)

        second.plugin.onDetachedFromActivity()
        firstScreen.finishDialog(firstScreen.dialogs.single(), Activity.RESULT_OK)
        assertEquals(listOf<Any?>("granted"), asked.given)
    }

    @Test
    fun aDialogClosedAtOnceIsToldFromACancelWhicheverEngineAsked() {
        val ui = engine()
        val screen = Screen()
        ui.show(screen)
        fun answerAfter(elapsedMs: Long, ask: () -> Answer): Any? {
            now += 60_000
            val answer = ask()
            now += elapsedMs
            screen.finishDialog(screen.dialogs.last(), Activity.RESULT_CANCELED)
            return answer.given.single()
        }
        for (asker in listOf(ui, engine())) {
            assertEquals("closedAtOnce", answerAfter(500, asker::ask))
            assertEquals("refused", answerAfter(501, asker::ask))
            assertEquals("CONSENT_CLOSED_AT_ONCE", answerAfter(500, asker::connect))
            assertEquals("DENIED", answerAfter(501, asker::connect))
        }
    }
}
