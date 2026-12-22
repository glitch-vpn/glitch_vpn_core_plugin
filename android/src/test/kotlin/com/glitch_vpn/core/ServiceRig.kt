package com.glitch_vpn.core

import android.app.Activity
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Bundle
import android.os.Handler
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.os.ResultReceiver
import androidx.core.app.NotificationCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.util.IdentityHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import org.mockito.MockSettings
import org.mockito.MockedConstruction
import org.mockito.Mockito
import org.mockito.Mockito.any
import org.mockito.Mockito.mock
import org.mockito.Mockito.withSettings
import org.mockito.invocation.InvocationOnMock

/**
 * The service and the plugins of several engines over Android classes that keep
 * what they are given. What the service posts runs on [runPosted].
 */
internal class ServiceRig : AutoCloseable {
    private val extras = IdentityHashMap<Any, MutableMap<String, Any?>>()
    private val constructions = mutableListOf<MockedConstruction<*>>()
    private val engines = mutableListOf<Engine>()
    private val sendToCore = GlitchVpnCorePlugin.sendCoreEventsTo
    private val bindToCore = GlitchVpnService.bindToCore
    private var tornDown = false

    /** What Android's consent answers; a dialog's intent when it is missing. */
    var consent: Intent? = null
    var consentsRead = 0

    /** False once the VPN is no longer this app's. */
    var establishes = true
    // A handler is stored for each kind.
    private val stored = mock(SharedPreferences::class.java)
    var timesBound = 0
    val sentToCore = mutableListOf<Long>()
    val established = mutableListOf<ParcelFileDescriptor>()
    private val vpnService = Mockito.mockStatic(VpnService::class.java)
    private val pendingIntents = Mockito.mockStatic(PendingIntent::class.java) { mock(PendingIntent::class.java) }
    val service: GlitchVpnService

    init {
        constructions += Mockito.mockConstruction(Handler::class.java) { handler, _ ->
            Mockito.`when`(handler.post(any())).thenAnswer { posted.add(it.getArgument(0)) }
            Mockito.`when`(handler.postDelayed(any(), Mockito.anyLong())).thenAnswer {
                delayed.add(it.getArgument<Long>(1) to it.getArgument(0))
            }
        }
        constructions += Mockito.mockConstruction(Intent::class.java, keeper())
        constructions += Mockito.mockConstruction(Bundle::class.java, keeper())
        constructions += Mockito.mockConstruction(
            NotificationCompat.Builder::class.java,
            withSettings().defaultAnswer {
                if (it.method.name == "build") mock(Notification::class.java) else it.mock
            },
        )
        constructions += Mockito.mockConstruction(VpnService.Builder::class.java) { builder, _ ->
            Mockito.`when`(builder.establish()).thenAnswer {
                if (!establishes) null else mock(ParcelFileDescriptor::class.java).also {
                    Mockito.`when`(it.fd).thenReturn(100 + established.size)
                    established += it
                }
            }
        }
        vpnService.`when`<Intent> { VpnService.prepare(any()) }.thenAnswer { consentsRead++; consent }
        GlitchVpnCorePlugin.sendCoreEventsTo = { sentToCore += it }
        GlitchVpnService.bindToCore = { timesBound++; true }

        service = Mockito.spy(GlitchVpnService())
        Mockito.doReturn(mock(PowerManager::class.java)).`when`(service).getSystemService(Context.POWER_SERVICE)
        Mockito.doReturn(mock(NotificationManager::class.java)).`when`(service)
            .getSystemService(Context.NOTIFICATION_SERVICE)
        val app = mock(ApplicationInfo::class.java) { "label" }
        Mockito.doReturn(app).`when`(service).applicationInfo
        val packages = mock(PackageManager::class.java) { if (it.method.name == "getApplicationInfo") app else null }
        Mockito.doReturn(packages).`when`(service).packageManager
        Mockito.doReturn("app.example").`when`(service).packageName
        Mockito.`when`(stored.contains(any())).thenReturn(true)
        Mockito.doReturn(stored).`when`(service)
            .getSharedPreferences(any(), Mockito.anyInt())
        service.onCreate()
    }

    private fun keeper(): MockSettings = withSettings().defaultAnswer { call -> keep(call) }

    private fun keep(call: InvocationOnMock): Any? {
        val kept = extras.getOrPut(call.mock) { mutableMapOf() }
        val name = call.method.name
        return when {
            name == "setAction" -> { kept["action"] = call.getArgument(0); call.mock }
            name == "getAction" -> kept["action"]
            name.startsWith("put") -> { kept[call.getArgument(0)] = call.getArgument(1); call.mock.takeIf { call.method.returnType == Intent::class.java } }
            name == "getParcelableExtra" -> (kept[call.getArgument(0)] as? ResultReceiver)?.let(::delivering)
            name.startsWith("get") && call.arguments.isNotEmpty() ->
                kept[call.getArgument(0)] ?: call.arguments.getOrNull(1)
            else -> Mockito.RETURNS_DEFAULTS.answer(call)
        }
    }

    private fun delivering(receiver: ResultReceiver): ResultReceiver = mock(ResultReceiver::class.java) { call ->
        if (call.method.name == "send") {
            receiver.javaClass.getDeclaredMethod("onReceiveResult", Int::class.java, Bundle::class.java)
                .apply { isAccessible = true }
                .invoke(receiver, call.getArgument(0), call.getArgument(1))
        }
        null
    }

    /** Runs between an isolate's request and the service's answer. */
    var beforeStart: () -> Unit = {}

    private val context = mock(Context::class.java) { call ->
        when (call.method.name) {
            "startService", "startForegroundService" -> { beforeStart(); service.onStartCommand(call.getArgument(0), 0, 0); null }
            "getPackageName" -> "app.example"
            "getSharedPreferences" -> stored
            else -> Mockito.RETURNS_DEFAULTS.answer(call)
        }
    }

    fun runPosted() {
        while (true) (posted.poll() ?: return).run()
    }

    /** What waits for [delayMs], whether or not it has been called off. */
    fun runDelayed(delayMs: Long) = delayed.filter { it.first == delayMs }.forEach { it.second.run() }

    fun act(action: String) {
        service.onStartCommand(Intent().apply { this.action = action }, 0, 0)
    }

    /** The engine a [systemStart] finds up, so that it makes none of its own. */
    fun startEngine(name: String) = Engine(name).also { systemStartEngine = it.engine }

    /** A tunnel's start that reaches the service after the plugin let it through. */
    fun queueTunnel(attempt: Long): Any? {
        var refusal: Any? = null
        val receiver = object : ResultReceiver(null) {
            override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
                refusal = resultData?.getString(GlitchVpnService.EXTRA_ERROR_CODE)
            }
        }
        service.onStartCommand(Intent().apply {
            action = GlitchVpnService.ACTION_START
            putExtra(GlitchVpnService.EXTRA_SYSTEM_START_ATTEMPT, attempt)
            putExtra(GlitchVpnService.EXTRA_RESULT_RECEIVER, receiver)
        }, 0, 0)
        return refusal
    }

    /** Android starts the service by itself; the attempt it names to the handler. */
    fun systemStart(): Long {
        act(GlitchVpnService.ACTION_QUICK_START)
        val starts = GlitchVpnService::class.java.getDeclaredField("systemStarts").apply { isAccessible = true }
        return checkNotNull((starts.get(service) as SystemStartSession).attempt)
    }

    /** One engine's isolate, as its plugin sees it. */
    inner class Engine(val name: String) {
        val plugin = GlitchVpnCorePlugin()
        val heard = mutableListOf<String>()
        var session: Long? = null
        var destroyed = false
        val executor: DartExecutor = mock(DartExecutor::class.java) { call ->
            when (call.method.name) {
                "getBinaryMessenger" -> call.mock
                "send" -> { heard += methodOf(call.getArgument(1)); null }
                else -> null
            }
        }
        val engine: FlutterEngine = mock(FlutterEngine::class.java) { call ->
            when (call.method.name) {
                "getDartExecutor" -> executor
                "destroy" -> { destroy(); null }
                else -> null
            }
        }
        private val binding = mock(FlutterPlugin.FlutterPluginBinding::class.java).also {
            Mockito.`when`(it.applicationContext).thenReturn(context)
            Mockito.`when`(it.binaryMessenger).thenReturn(executor as BinaryMessenger)
        }

        init {
            plugin.onAttachedToEngine(binding)
            engines += this
            call("offerCorePort", (engines.size).toLong())
        }

        fun show() = apply {
            val activity = mock(ActivityPluginBinding::class.java)
            Mockito.`when`(activity.activity).thenReturn(mock(Activity::class.java))
            plugin.onAttachedToActivity(activity)
        }

        /** The answer, null while there is none; [answered] hears one that comes later too. */
        fun call(method: String, arguments: Any? = null, answered: (Any?) -> Unit = {}): Any? {
            var given: Any? = null
            plugin.onMethodCall(MethodCall(method, arguments), object : MethodChannel.Result {
                override fun success(result: Any?) { given = result; answered(result) }
                override fun error(code: String, message: String?, details: Any?) { given = "$code: $message" }
                override fun notImplemented() = error("$method is not implemented")
            })
            return given
        }

        fun openTunnel(attempt: Long? = null, addresses: List<String>? = null): Any? = call(
            "prepareTunnel",
            mapOf(
                "notification" to texts, "engineEnded" to true,
                "systemStartAttempt" to attempt, "addresses" to addresses,
            ),
        ).also(::keepSession)

        fun openProxy() = call("startProxySession", mapOf("notification" to texts)).also(::keepSession)

        private fun keepSession(opened: Any?) {
            ((opened as? Map<*, *>)?.get("session") as? Long)?.let { session = it }
        }

        fun phase(phase: String) = call("showNotificationPhase", mapOf("phase" to phase, "session" to session))

        fun stopTunnel() = call("stopTunnel", mapOf("session" to session))

        fun destroy() {
            if (destroyed) return
            destroyed = true
            engines -= this
            plugin.onDetachedFromEngine(binding)
        }
    }

    override fun close() {
        if (tornDown) return
        tornDown = true
        engines.toList().forEach { it.destroy() }
        service.onDestroy()
        systemStartEngine = null
        GlitchVpnCorePlugin.sendCoreEventsTo = sendToCore
        GlitchVpnService.bindToCore = bindToCore
        constructions.forEach { it.close() }
        vpnService.close()
        pendingIntents.close()
        posted.clear()
        delayed.clear()
    }

    companion object {
        // One handler outlives a rig, as the process does the service.
        private val posted = ConcurrentLinkedQueue<Runnable>()
        private val delayed = ConcurrentLinkedQueue<Pair<Long, Runnable>>()

        private val texts = listOf(
            "title", "channel", "connecting", "connected", "disconnecting", "disconnectAction",
            "bytes", "kilobytes", "megabytes", "gigabytes", "terabytes",
        ).associateWith { it }

        private val engineField = GlitchVpnService::class.java.getDeclaredField("systemStartEngine").apply { isAccessible = true }

        var systemStartEngine: FlutterEngine?
            get() = engineField.get(null) as FlutterEngine?
            set(value) = engineField.set(null, value)

        private fun methodOf(message: ByteBuffer): String {
            message.rewind()
            return StandardMethodCodec.INSTANCE.decodeMethodCall(message).method
        }
    }
}
