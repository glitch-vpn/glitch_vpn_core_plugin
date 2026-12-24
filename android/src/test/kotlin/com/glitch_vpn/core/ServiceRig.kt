package com.glitch_vpn.core

import android.app.Activity
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.SharedPreferences
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.os.Process
import android.os.ResultReceiver
import android.os.SystemClock
import android.provider.Settings
import androidx.core.app.NotificationCompat
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.loader.FlutterLoader
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.lang.reflect.Field
import java.nio.ByteBuffer
import java.util.IdentityHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.mockito.MockSettings
import org.mockito.MockedConstruction
import org.mockito.MockedStatic
import org.mockito.Mockito
import org.mockito.Mockito.any
import org.mockito.Mockito.mock
import org.mockito.Mockito.withSettings
import org.mockito.invocation.InvocationOnMock

/**
 * The service and the plugins of several engines over Android classes that keep
 * what they are given. What the service posts runs on [runPosted], and what it
 * posts for later on [pass].
 */
internal class ServiceRig : AutoCloseable {
    private val extras = IdentityHashMap<Any, MutableMap<String, Any?>>()
    private val constructions = mutableListOf<MockedConstruction<*>>()
    val engines = mutableListOf<Engine>()
    private val sendToCore = GlitchVpnCorePlugin.sendCoreEventsTo
    private val bindToCore = GlitchVpnService.bindToCore
    private val stopInCore = GlitchVpnService.stopInCore
    private var tornDown = false

    /** What Android's consent answers; a dialog's intent when it is missing. */
    var consent: Intent? = null
    var consentsRead = 0

    /** False once the VPN is no longer this app's. */
    var establishes = true

    /** The transports of the networks that are up. */
    var networks = listOf<Int>()

    /** What the service is bound to itself with. */
    var ownBindings = mutableListOf<ServiceConnection>()
    var storageWrites = true

    /** Runs while a commit is still being written. */
    var duringCommit: () -> Unit = {}
    var unbinds = true
    private val disk = mutableMapOf<String, String?>()
    private val process = Mockito.mockStatic(Process::class.java)
    var pid = 1234
    private val global = Mockito.mockStatic(Settings.Global::class.java)
    var bootCount = 7
    private val kept = mutableMapOf<String, String?>()
    private val sessionPrefs = mock(SharedPreferences::class.java)
    // A handler is stored for each kind.
    private val stored = mock(SharedPreferences::class.java)
    var timesBound = 0
    var wakeLockHeld = false
        private set
    var notificationUp = false
        private set
    private val wakeLock = mock(PowerManager.WakeLock::class.java) { call ->
        when (call.method.name) {
            "isHeld" -> wakeLockHeld
            "acquire" -> { wakeLockHeld = true; null }
            "release" -> { wakeLockHeld = false; null }
            else -> null
        }
    }
    val sentToCore = mutableListOf<Long>()

    /** What the core does with the service's stop, on the thread it is asked on. */
    @Volatile var coreStops: () -> Unit = {}
    private val stopsAsked = ConcurrentLinkedQueue<Long>()
    val established = mutableListOf<ParcelFileDescriptor>()
    private val vpnService = Mockito.mockStatic(VpnService::class.java)
    private val clock = Mockito.mockStatic(SystemClock::class.java)
    private val pendingIntents = Mockito.mockStatic(PendingIntent::class.java) { mock(PendingIntent::class.java) }

    /** Android numbers the commands it hands to the service. */
    var lastStartId = 0
        private set
    private var flutter: MockedStatic<FlutterInjector>? = null
    lateinit var service: GlitchVpnService
        private set

    init {
        constructions += Mockito.mockConstruction(Handler::class.java) { handler, _ ->
            Mockito.`when`(handler.post(any())).thenAnswer { posted.add(it.getArgument(0)) }
            Mockito.`when`(handler.postDelayed(any(), Mockito.anyLong()))
                .thenAnswer { delayed.add(Delayed(now + it.getArgument<Long>(1), it.getArgument(0))) }
            Mockito.`when`(handler.removeCallbacks(any())).thenAnswer { removed ->
                delayed.removeAll { it.action === removed.getArgument(0) }
                null
            }
        }
        constructions += Mockito.mockConstruction(Intent::class.java, keeper()) { intent, made ->
            (made.arguments().firstOrNull() as? String)?.let { extras.getOrPut(intent) { mutableMapOf() }["action"] = it }
        }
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
        clock.`when`<Long> { SystemClock.elapsedRealtime() }.thenAnswer { now }
        vpnService.`when`<Intent> { VpnService.prepare(any()) }.thenAnswer { consentsRead++; consent }
        GlitchVpnCorePlugin.sendCoreEventsTo = { sentToCore += it }
        GlitchVpnService.bindToCore = { timesBound++; true }
        GlitchVpnService.stopInCore = { stopsAsked += it; coreStops() }

        process.`when`<Int> { Process.myPid() }.thenAnswer { pid }
        global.`when`<Int> { Settings.Global.getInt(any(), Mockito.eq(Settings.Global.BOOT_COUNT), Mockito.anyInt()) }
            .thenAnswer { bootCount }
        Mockito.`when`(stored.contains(any())).thenReturn(true)
        Mockito.`when`(sessionPrefs.getString(any(), any())).thenAnswer { kept[it.getArgument(0)] ?: it.getArgument(1) }
        Mockito.`when`(sessionPrefs.edit()).thenAnswer { edit() }
        Mockito.`when`(stored.edit()).thenAnswer { edit() }
        resetProcess()
        createService()
    }

    private fun resetProcess() {
        for ((name, fresh) in listOf("pending" to null, "writtenHere" to false, "opening" to false)) {
            PluginPrefs::class.java.getDeclaredField(name).apply { isAccessible = true }.set(null, fresh)
        }
    }

    private fun createService(started: Boolean = true) {
        service = Mockito.spy(GlitchVpnService())
        val power = mock(PowerManager::class.java) { if (it.method.name == "newWakeLock") wakeLock else null }
        Mockito.doReturn(power).`when`(service).getSystemService(Context.POWER_SERVICE)
        val notifications = mock(NotificationManager::class.java) {
            if (it.method.name == "notify") notificationUp = true
            null
        }
        Mockito.doReturn(notifications).`when`(service).getSystemService(Context.NOTIFICATION_SERVICE)
        Mockito.doAnswer { notificationUp = true; null }.`when`(service).startForeground(Mockito.anyInt(), any())
        Mockito.doAnswer {
            if (it.getArgument<Int>(0) == Service.STOP_FOREGROUND_REMOVE) notificationUp = false
            null
        }.`when`(service).stopForeground(Mockito.anyInt())
        val app = mock(ApplicationInfo::class.java) { "label" }
        Mockito.doReturn(app).`when`(service).applicationInfo
        val packages = mock(PackageManager::class.java) { if (it.method.name == "getApplicationInfo") app else null }
        Mockito.doReturn(packages).`when`(service).packageManager
        Mockito.doReturn("app.example").`when`(service).packageName
        Mockito.doAnswer { ownBindings.add(it.getArgument(1)) }.`when`(service)
            .bindService(any(), any(), Mockito.anyInt())
        Mockito.doAnswer {
            require(unbinds && ownBindings.remove(it.getArgument(0))) { "Service not registered" }
            null
        }.`when`(service).unbindService(any())
        Mockito.doAnswer { preferences(it.getArgument(0)) }.`when`(service)
            .getSharedPreferences(any(), Mockito.anyInt())
        Mockito.doAnswer { disk.clear(); true }.`when`(service).deleteSharedPreferences("glitch_vpn_core_session")
        if (started) service.onCreate()
    }

    /**
     * The process dies where it stands: nothing of it runs any more, and only
     * what was stored with a commit is left.
     */
    fun die(started: Boolean = true) {
        pid++
        resetProcess()
        kept.clear()
        kept.putAll(disk)
        engines.toList().forEach { it.destroy() }
        posted.clear()
        delayed.clear()
        ownBindings.clear()
        wakeLockHeld = false
        for ((name, fresh) in listOf(
            "instance" to null, "systemStartEngine" to null, "wakeLock" to null,
            "inForeground" to false, "disconnectAsked" to false, "phase" to SessionPhase.Idle,
        )) {
            GlitchVpnService::class.java.getDeclaredField(name).apply { isAccessible = true }.set(null, fresh)
        }
        createService(started)
    }

    fun storedSession(value: String) {
        kept["session"] = value
        disk["session"] = value
    }

    private fun preferences(name: String): SharedPreferences =
        if (name == "glitch_vpn_core_session") sessionPrefs else stored

    private fun edit(): SharedPreferences.Editor {
        val changes = mutableListOf<() -> Unit>()
        return mock(SharedPreferences.Editor::class.java) { call ->
            when (call.method.name) {
                "putString" -> { changes += { kept[call.getArgument(0)] = call.getArgument(1) }; call.mock }
                "apply" -> null
                "commit" -> {
                    duringCommit()
                    changes.forEach { it() }
                    if (storageWrites) disk.putAll(kept)
                    storageWrites
                }
                else -> call.mock
            }
        }
    }

    private fun connectivity(): ConnectivityManager {
        val up = networks.associateBy { mock(Network::class.java) }
        return mock(ConnectivityManager::class.java) { call ->
            when (call.method.name) {
                "getAllNetworks" -> up.keys.toTypedArray()
                "getNetworkCapabilities" -> mock(NetworkCapabilities::class.java) {
                    it.method.name == "hasTransport" && it.getArgument<Int>(0) == up[call.getArgument(0)]
                }
                else -> null
            }
        }
    }

    private fun keeper(): MockSettings = withSettings().defaultAnswer { call -> keep(call) }

    private fun keep(call: InvocationOnMock): Any? {
        val kept = extras.getOrPut(call.mock) { mutableMapOf() }
        val name = call.method.name
        return when {
            name == "setAction" -> { kept["action"] = call.getArgument(0); call.mock }
            name == "getAction" -> kept["action"]
            name == "setClass" -> call.mock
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
            "startService", "startForegroundService" -> { beforeStart(); service.onStartCommand(call.getArgument(0), 0, ++lastStartId); null }
            "getPackageName" -> "app.example"
            "getSharedPreferences" -> preferences(call.getArgument(0))
            "deleteSharedPreferences" -> {
                check(call.getArgument<String>(0) == "glitch_vpn_core_session")
                disk.clear()
                true
            }
            "getSystemService" -> if (call.getArgument<Any>(0) == Context.CONNECTIVITY_SERVICE) connectivity() else null
            else -> Mockito.RETURNS_DEFAULTS.answer(call)
        }
    }

    /** The sessions the service has asked the core to stop, once every call it made has returned. */
    fun stopsInCore(): List<Long> {
        check(coreCallsReturn()) { CORE_HOLDS_THREAD }
        return stopsAsked.toList()
    }

    private fun coreCallsReturn(): Boolean {
        val returned = CountDownLatch(1)
        val calls = GlitchVpnService::class.java.getDeclaredField("coreCalls").apply { isAccessible = true }
        (calls.get(null) as CoreCallThread).callInTurn { returned.countDown() }
        return returned.await(5, TimeUnit.SECONDS)
    }

    fun runPosted() {
        while (true) (posted.poll() ?: return).run()
    }

    /** Time goes by, with whatever was posted for it. */
    fun pass(ms: Long) {
        now += ms
        while (true) {
            val due = delayed.filter { it.at <= now }.minByOrNull { it.at } ?: return
            delayed -= due
            due.action.run()
        }
    }

    /** What Android does with the service if its process dies now. */
    fun act(action: String): Int = service.onStartCommand(Intent().apply { this.action = action }, 0, ++lastStartId)

    fun actNaming(action: String, attempt: Long): Int = service.onStartCommand(Intent().apply {
        this.action = action
        putExtra(GlitchVpnService.EXTRA_SYSTEM_START_ATTEMPT, attempt)
    }, 0, ++lastStartId)

    /** Android starts the service again after its process died; the attempt, null if it stops at once. */
    fun restart(): Long? {
        startEngine("restart")
        service.onStartCommand(null, 0, ++lastStartId)
        return attempt()
    }

    /** Android hands out again a start the process died in. */
    fun retry(action: String): Long? {
        startEngine("restart")
        service.onStartCommand(Intent().apply { this.action = action }, Service.START_FLAG_RETRY, ++lastStartId)
        return attempt()
    }

    /** Android's version, 0 until it is told. */
    fun runOn(sdk: Int) = setSdk(sdk)

    /** From here on the service can make engines of its own, as with no app running. The last is in [engines]. */
    fun makeHeadlessEngines() {
        val loader = mock(FlutterLoader::class.java) { if (it.method.name == "findAppBundlePath") "bundle" else null }
        val injector = mock(FlutterInjector::class.java) { if (it.method.name == "flutterLoader") loader else null }
        flutter = Mockito.mockStatic(FlutterInjector::class.java) { injector }
        constructions += Mockito.mockConstruction(FlutterEngine::class.java) { made, _ ->
            val headless = Engine("headless")
            Mockito.`when`(made.dartExecutor).thenReturn(headless.executor)
            Mockito.`when`(made.destroy()).thenAnswer { headless.destroy() }
        }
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
        }, 0, ++lastStartId)
        return refusal
    }

    /** Android starts the service by itself; the attempt it names to the handler. */
    fun systemStart(): Long {
        act(GlitchVpnService.ACTION_QUICK_START)
        return checkNotNull(attempt())
    }

    fun attempt(): Long? {
        val starts = GlitchVpnService::class.java.getDeclaredField("systemStarts").apply { isAccessible = true }
        return (starts.get(service) as SystemStartSession).attempt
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

        fun openTunnel(
            attempt: Long? = null,
            addresses: List<String>? = null,
            disconnectAsked: Boolean = false,
        ): Any? = call(
            "prepareTunnel",
            mapOf(
                "notification" to texts, "engineEnded" to true,
                "systemStartAttempt" to attempt, "addresses" to addresses,
                "disconnectAsked" to disconnectAsked,
            ),
        ).also(::keepSession)

        fun openProxy(disconnectAsked: Boolean = false) =
            call("startProxySession", mapOf("notification" to texts, "disconnectAsked" to disconnectAsked)).also(::keepSession)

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
        // The thread outlives the rig: a stop still waiting there would reach the next one.
        val coreIsDone = coreCallsReturn()
        GlitchVpnCorePlugin.sendCoreEventsTo = sendToCore
        GlitchVpnService.bindToCore = bindToCore
        GlitchVpnService.stopInCore = stopInCore
        constructions.forEach { it.close() }
        vpnService.close()
        process.close()
        global.close()
        clock.close()
        pendingIntents.close()
        flutter?.close()
        setSdk(0)
        posted.clear()
        delayed.clear()
        check(coreIsDone) { CORE_HOLDS_THREAD }
    }

    companion object {
        private const val CORE_HOLDS_THREAD = "The core still holds the service's thread"

        // One handler outlives a rig, as the process does the service.
        private val posted = ConcurrentLinkedQueue<Runnable>()
        private val delayed = mutableListOf<Delayed>()
        private var now = 0L

        private class Delayed(val at: Long, val action: Runnable)

        private val texts = listOf(
            "title", "channel", "connecting", "connected", "disconnecting", "disconnectAction",
            "bytes", "kilobytes", "megabytes", "gigabytes", "terabytes",
        ).associateWith { it }

        // Reflection may not write a static final field, and Unsafe is not on
        // Android's compile classpath.
        private fun setSdk(sdk: Int) {
            val type = Class.forName("sun.misc.Unsafe")
            val unsafe = type.getDeclaredField("theUnsafe").apply { isAccessible = true }.get(null)
            val field = Build.VERSION::class.java.getField("SDK_INT")
            val base = type.getMethod("staticFieldBase", Field::class.java).invoke(unsafe, field)
            val offset = type.getMethod("staticFieldOffset", Field::class.java).invoke(unsafe, field)
            type.getMethod("putInt", Any::class.java, Long::class.java, Int::class.java).invoke(unsafe, base, offset, sdk)
        }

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
