package com.glitch_vpn.core

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.TrafficStats
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.util.Log
import androidx.annotation.VisibleForTesting
import androidx.core.app.NotificationCompat
import java.util.Locale
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class GlitchVpnService : VpnService() {

    companion object {
        const val ACTION_START      = "com.glitch_vpn.core.ACTION_START"
        const val ACTION_START_PROXY = "com.glitch_vpn.core.ACTION_START_PROXY"
        const val ACTION_SYSTEM_START_DECLINED = "com.glitch_vpn.core.ACTION_SYSTEM_START_DECLINED"
        const val ACTION_DISCONNECT = "com.glitch_vpn.core.ACTION_DISCONNECT"
        const val ACTION_FINALIZE   = "com.glitch_vpn.core.ACTION_FINALIZE"
        const val ACTION_UPDATE     = "com.glitch_vpn.core.ACTION_UPDATE"
        const val ACTION_DISCONNECTING = "com.glitch_vpn.core.ACTION_DISCONNECTING"
        const val ACTION_SESSION_PHASE = "com.glitch_vpn.core.SESSION_PHASE"

        /**
         * For the app's own native code, a quick settings tile among them: a
         * foreground start of this service that runs the stored system-start
         * handler with the reason `quickAction`. Over a session that is being
         * disconnected it waits for the end of that one.
         */
        const val ACTION_QUICK_START = "com.glitch_vpn.core.ACTION_QUICK_START"

        const val EXTRA_ADDRESSES = "addresses"
        const val EXTRA_ROUTES    = "routes"
        const val EXTRA_MTU       = "mtu"
        const val EXTRA_NOTIFICATION_TEXTS = "notificationTexts"
        const val EXTRA_COUNTRY_LINE = "countryLine"
        const val EXTRA_DNS       = "dnsAddress"
        const val EXTRA_SPLIT_TYPE = "splitType"
        const val EXTRA_SPLIT_APPS = "splitApps"
        internal const val EXTRA_ENGINE_ENDED = "engineEnded"
        internal const val EXTRA_SYSTEM_START_ATTEMPT = "systemStartAttempt"
        internal const val EXTRA_SESSION = "session"

        const val EXTRA_RESULT_RECEIVER = "com.glitch_vpn.core.EXTRA_RESULT_RECEIVER"
        const val EXTRA_FD    = "com.glitch_vpn.core.EXTRA_FD"
        const val EXTRA_ERROR = "com.glitch_vpn.core.EXTRA_ERROR"
        const val EXTRA_ERROR_CODE = "com.glitch_vpn.core.EXTRA_ERROR_CODE"
        const val RESULT_SESSION_READY = 1
        const val RESULT_SESSION_ERROR = -1

        private const val NOTIF_CHANNEL_ID = "glitch_vpn_core"
        internal const val NOTIF_ID = 1
        private const val TAG = "GlitchVpnService"
        // Mirrors GlitchVpnCoreConfig.defaultTunMtu in Dart.
        internal const val DEFAULT_TUN_MTU = 1420
        private const val INTERACTIVE_POLL_MS = 1_000L
        private const val SCREEN_OFF_POLL_MS = 15_000L

        // Past the 15 s Dart waits for the old engine's stop.
        private const val REPLACE_LIMIT_MS = 30_000L

        // A session this old shows that Android's restart did not lead
        // straight back to the crash.
        private const val RESTART_LASTED_MS = 60_000L

        /**
         * The session's phase, from any thread of the app's process. A change,
         * and the service's stop, is announced by an [ACTION_SESSION_PHASE]
         * broadcast to this package, which carries nothing: receivers read this.
         */
        @Volatile var phase: SessionPhase = SessionPhase.Idle
            private set

        /**
         * The app's Disconnect waits for the start that was asked for last, and
         * ends it: that session is not wanted. Main thread.
         */
        internal var disconnectAsked = false

        /** A tile or shortcut pressed Disconnect, possibly before Android has delivered a restart. Main thread. */
        @androidx.annotation.MainThread
        fun disconnectFromQuickAction(context: Context) {
            instance?.handleActionDisconnect() ?: PluginPrefs.forgetSession(context)
        }

        internal val isCreated: Boolean get() = instance != null
        internal val sessionKind: SessionKind? get() = instance?.heldSession?.kind
        internal val replacingTunnel: Boolean get() = instance?.heldSession?.replacingTunnel == true
        internal val currentSession: Long? get() = instance?.sessions?.current

        internal fun holds(session: Long): Boolean =
            instance?.let { it.heldSession.held && it.sessions.isCurrent(session) } == true

        /** [session], null for a cancelled start, is over, and another is held or a system start is preparing one. */
        internal fun hasBegunAnotherThan(session: Long?): Boolean {
            val service = instance ?: return false
            return (session == null || !service.sessions.isCurrent(session)) &&
                (service.heldSession.held || service.systemStarts.attempt != null)
        }

        internal val proxyMayReplace: Boolean get() = instance?.allowsSession(SessionKind.Proxy) ?: true

        /**
         * The engine of [session] is about to stop for a session that replaces
         * it. A direct call on the main thread, so it is done before the stop.
         */
        internal fun beginReplace(session: Long?) {
            instance?.beginReplace(session)
        }

        internal fun showConnectionNotification(
            session: Long?,
            phase: String,
            swapRevision: Long?,
            clearCountry: Boolean,
        ) {
            instance?.showConnectionNotification(session, phase, swapRevision, clearCountry)
        }

        private val headlessDisconnect = HeadlessDisconnect()
        private val headlessHandler by lazy { Handler(Looper.getMainLooper()) }
        private val headlessEngines = HashMap<Int, FlutterEngine>()
        private val headlessTimeouts = HashMap<Int, Runnable>()
        // Keyed by the engine's DartExecutor, which is the messenger a plugin's
        // binding hands out; its binaryMessenger is a different object.
        private val headlessMessengers = HashMap<BinaryMessenger, Int>()
        // Runs the app's system-start handler and stays for the session it
        // starts: that isolate's Dart can disconnect the engine it started.
        @Volatile private var systemStartEngine: FlutterEngine? = null
        private val cancelledSystemStartEngines = HashMap<Long, CancelledSystemStartEngine>()
        @Volatile private var wakeLock: android.os.PowerManager.WakeLock? = null
        @Volatile private var instance: GlitchVpnService? = null

        @VisibleForTesting
        internal var bindToCore: (GlitchVpnService) -> Boolean = { it.nativeBindSessionGuard() }

        @VisibleForTesting
        internal var stopInCore: (session: Long) -> Unit = { nativeStopSession(it) }

        // The core is one per process, and so is the thread the service calls
        // it on: a call still blocked when a service is re-created holds back
        // the next instance's calls too, rather than parking a thread each.
        private val coreCalls = CoreCallThread()

        /**
         * The reason the handler of [attempt] should act on, null once that
         * attempt is over. Reading it is what a later
         * decline compares, so a reason raised after this read is not the
         * one the handler answered.
         */
        internal fun readSystemStartReason(attempt: Long): String? =
            instance?.systemStarts?.readReason(attempt)

        internal fun isSystemStartCurrent(attempt: Long): Boolean =
            instance?.systemStarts?.isCurrent(attempt) == true

        /** Android restarted the service after its process died, and [attempt] answers that. */
        internal fun isRestart(attempt: Long): Boolean =
            instance?.systemStarts?.reasonOf(attempt) == SystemStarts.REASON_RESTART

        internal fun cancelPendingSystemStart(): Boolean = instance?.cancelSystemStart() == true

        internal fun onCancelledSystemStartDone(attempt: Long, messenger: BinaryMessenger?, disconnect: Boolean) {
            val retired = cancelledSystemStartEngines[attempt] ?: return
            if (retired.engine.dartExecutor !== messenger) return
            if (disconnect) retired.disconnectDone = true else retired.startDone = true
            if (retired.startDone && retired.disconnectDone) {
                headlessHandler.post { destroyCancelledSystemStartEngine(attempt) }
            }
        }

        private fun destroyCancelledSystemStartEngine(attempt: Long) {
            val retired = cancelledSystemStartEngines.remove(attempt) ?: return
            headlessHandler.removeCallbacks(retired.timeout)
            try { retired.engine.destroy() } catch (_: Throwable) {}
        }

        /** The service is up and in the foreground, so a plain start reaches it from anywhere. */
        @Volatile var inForeground: Boolean = false
            private set

        private var neutralSessionName: String? = null

        /**
         * Call on the main thread at process start and whenever the launcher identity changes.
         * A name puts the state in the notification title now and names the next tunnel.
         * Null restores the title supplied by the app.
         */
        fun setNeutralSessionName(name: String?) {
            if (neutralSessionName == name) return
            neutralSessionName = name
            if (inForeground) instance?.refreshNotification(renameChannel = true)
        }

        internal fun armSessionGuard(
            swapId: String,
            addresses: List<String>?,
            routes: List<String>?,
            dns: Array<String>?,
            mtu: Int,
            splitType: String?,
            splitApps: List<String>,
            awaited: () -> Boolean,
            answer: (Boolean) -> Unit,
        ) {
            val service = instance ?: return answer(false)
            service.armSessionGuard(swapId, addresses, routes, dns, mtu, splitType, splitApps, awaited, answer)
        }

        @JvmStatic
        fun confirmSessionGuard(swapId: String): Boolean =
            instance?.sessionGuards?.confirm(swapId) == true

        @JvmStatic
        fun finishSessionGuard(swapId: String) {
            val service = instance ?: return
            service.sessionGuards.finish(swapId, service.sessions, { service.mainHandler.post(it) }) {
                if (instance === service && service.heldSession.kind == SessionKind.Tunnel &&
                    !service.heldSession.replacing) {
                    service.handleActionFinalize()
                }
            }
        }

        /**
         * The core runs nothing any more for the start that named [session],
         * told on a thread of the core that holds its lock. It can name one
         * that another has replaced, or say so twice.
         */
        @JvmStatic
        fun sessionOver(session: Long) {
            val service = instance ?: return
            service.mainHandler.post {
                if (instance === service && service.sessions.isCurrent(session) && !service.heldSession.replacing) {
                    service.handleActionFinalize(coreStopped = true)
                }
            }
        }

        internal fun dropSessionGuard(swapId: String) {
            instance?.sessionGuards?.drop(swapId)
        }

        internal fun invalidateSessionGuards(session: Long?) {
            val service = instance ?: return
            if (service.sessions.isEndedBy(session)) service.sessionGuards.clear()
        }

        private fun channelOf(engine: FlutterEngine) =
            MethodChannel(engine.dartExecutor.binaryMessenger, GlitchVpnCorePlugin.CHANNEL_NAME)

        /** The headless entry returned. Destroys the engine that reported it. */
        fun onHeadlessDisconnectDone(messenger: BinaryMessenger) {
            val id = headlessMessengers[messenger] ?: return
            headlessHandler.post { destroyHeadlessEngine(id, fromBackstop = false) }
        }

        private fun destroyHeadlessEngine(id: Int, fromBackstop: Boolean) {
            headlessTimeouts.remove(id)?.let { headlessHandler.removeCallbacks(it) }
            val engine = headlessEngines.remove(id)
            if (engine != null) {
                headlessMessengers.remove(engine.dartExecutor)
                try {
                    engine.destroy()
                } catch (_: Throwable) {}
            }
            if (fromBackstop) headlessDisconnect.backstop(id) else headlessDisconnect.done(id)
        }

        /** False for a cancelled start's engine, which only waits for its handler to return. */
        internal fun runsSystemStart(messenger: BinaryMessenger?): Boolean =
            messenger != null && systemStartEngine?.dartExecutor === messenger

        /**
         * Points the core's events at a Dart port, 0 for none. The port's
         * isolate has called `InitDartApiDL`. Returns at once.
         */
        @JvmStatic
        external fun nativeSendEventsTo(port: Long)

        /**
         * Stops whatever the core starts or runs while [session] is the last
         * one a start named to it. Any other name, and a stop already under
         * way, change nothing. It can wait for the core: only coreCalls calls it.
         */
        @JvmStatic
        private external fun nativeStopSession(session: Long)

        /**
         * (always-on, lockdown) while a tunnel runs; null with none or below
         * Android 10. Android answers only once the tunnel is up.
         */
        fun alwaysOnState(): Pair<Boolean, Boolean>? {
            val svc = instance ?: return null
            if (!svc.heldSession.hasInterface || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
            return svc.isAlwaysOn to svc.isLockdownEnabled
        }

        // Resolves the JNI symbol; Dart's dlopen maps the same in-process copy,
        // so this reads the live engine's counters (one Go runtime).
        init {
            try {
                System.loadLibrary("glitchcore")
            } catch (t: Throwable) {
                Log.w(TAG, "loadLibrary glitchcore failed: ${t.message}")
            }
        }
    }

    private class StuckDisconnect(val session: Long, val atMs: Long, val finalize: Runnable)

    private class CancelledSystemStartEngine(
        val engine: FlutterEngine,
        val timeout: Runnable,
        var disconnectDone: Boolean,
        var startDone: Boolean = false,
    )

    // "rx,tx,link" from the Go core, or "" while no engine runs - answers after the
    // Dart isolate is gone. Its counts are the proxied traffic only. Only
    // coreCalls calls it.
    private external fun nativeEngineTraffic(): String

    private external fun nativeBindSessionGuard(): Boolean

    // Direct, not through coreCalls: callIfIdle drops a call that overlaps
    // another, and a notice must not be dropped. Returns at once. A reset
    // does nothing when no session is running.
    private external fun nativeEngineUnderlyingNetwork(
        transport: Int,
        networkId: Long,
        notice: Int,
        reset: Int,
    )

    // This app's bytes on the network when the session started.
    private var uidRxAtStart = TrafficStats.UNSUPPORTED.toLong()
    private var uidTxAtStart = TrafficStats.UNSUPPORTED.toLong()

    // Keepalive: periodic notification updates signal the OS the service is active,
    // discouraging aggressive OEM battery management from freezing the process.
    private var keepAliveRunnable: Runnable? = null
    private var screenReceiver: BroadcastReceiver? = null
    private var connectedSinceMs: Long = 0L
    private var sessionStartedAtMs = 0L

    private var connected = false
    private var switching = false
    private var link: EngineLink? = null
    private var texts: NotificationTexts? = null
    private var countryLine: String = ""
    private var statsLine: String = ""
    @Volatile private var disconnecting: Boolean = false
    private var finalized = false
    private var lastStartId = 0

    private val heldSession = ServiceSession<ParcelFileDescriptor> { Log.w(TAG, "PFD close error: ${it.message}") }

    // Delayed callbacks act only for the session that posted them.
    private val sessions = SessionGeneration()
    private val sessionGuards = SessionGuards()
    private val sessionStops = SessionStop(sessions)
    private val revokeWatches = SessionRevokeWatch()
    private val systemStarts = SystemStartSession()
    private val ownBinding = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) = Unit
        override fun onServiceDisconnected(name: ComponentName?) = Unit
    }
    private var boundToItself = false
    private val mainHandler = Handler(Looper.getMainLooper())
    private var stuckDisconnect: StuckDisconnect? = null
    private var defaultNetworkCallback: ConnectivityManager.NetworkCallback? = null
    private var networkFollow: DefaultNetworkFollow<Network>? = null
    private var followedNetwork: Network? = null

    override fun onBind(intent: Intent?): IBinder? = super.onBind(intent)

    override fun onCreate() {
        super.onCreate()
        instance = this
        bindCoreCalls()
    }

    // What the core calls here: the session guard's two methods and sessionOver.
    private fun bindCoreCalls(): Boolean =
        try { bindToCore(this) } catch (_: LinkageError) { false }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        // Android hands a start out again when the process died before it was
        // done. Whoever would get its tunnel died too: it is a restart.
        val orphaned = flags and Service.START_FLAG_RETRY != 0 &&
            (intent?.action == ACTION_START || intent?.action == ACTION_START_PROXY)
        val action = intent?.action?.takeUnless { orphaned }
        Log.i(TAG, "onStartCommand action=${intent?.action} orphaned=$orphaned")
        // It may have been a foreground start, which has to reach
        // startForeground even if the service then stops.
        val foregroundRestart = orphaned || action == SystemStarts.ACTION_RESTART
        if (!sessions.isEndedBy(intent.endedSession())) {
            Log.i(TAG, "$action names an earlier session: nothing to do")
            if (foregroundRestart) answerRefusedStart() else stopIfIdle()
            return ifKilled()
        }

        return when (action) {
            ACTION_DISCONNECT -> handleActionDisconnect()
            ACTION_DISCONNECTING -> handleActionDisconnecting()
            ACTION_FINALIZE   -> handleActionFinalize()
            ACTION_UPDATE     -> {
                acquireWakeLock()
                handleActionUpdate(intent)
            }
            ACTION_START      -> handleActionStart(intent, SessionKind.Tunnel)
            ACTION_START_PROXY -> handleActionStart(intent, SessionKind.Proxy)
            ACTION_SYSTEM_START_DECLINED -> handleSystemStartDeclined(intent.systemStartAttempt())
            // Not one of the session actions. A null intent is a sticky
            // restart; boot and package-replace are the receivers; a quick
            // action is the app's own native code; the rest (always-on,
            // android.net.VpnService) stays always-on.
            else -> handleSystemStart(
                SystemStarts.systemStartReason(action, intent != null && !orphaned),
                foregroundRestart = foregroundRestart,
            )
        }
    }

    // A session on its way out does not come back.
    private fun ifKilled(): Int =
        if (heldSession.held && !disconnecting) Service.START_STICKY else Service.START_NOT_STICKY

    private fun Intent?.systemStartAttempt(): Long? =
        this?.getLongExtra(EXTRA_SYSTEM_START_ATTEMPT, 0L)?.takeIf { it != 0L }

    private fun Intent?.endedSession(): Long? =
        this?.getLongExtra(EXTRA_SESSION, 0L)?.takeIf { it != 0L }

    private fun currentPhase(foreground: Boolean = inForeground): SessionPhase =
        sessionPhase(foreground, heldSession.held, connected, disconnecting, link)

    private fun publishPhase(stopped: Boolean = false) {
        val next = currentPhase()
        if (!stopped && phase == next) return
        phase = next
        sendBroadcast(Intent(ACTION_SESSION_PHASE).setPackage(packageName))
    }

    private fun resetConnectionState(switching: Boolean = false) {
        disconnecting = false
        finalized = false
        connected = false
        this.switching = switching
        link = null
        connectedSinceMs = 0L
        countryLine = ""
        statsLine = ""
    }

    private fun acquireWakeLock() {
        if (wakeLock == null) {
            val pm = getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
            wakeLock = pm.newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "GlitchVpn::CoreWakeLock")
            wakeLock?.setReferenceCounted(false)
        }
        if (wakeLock?.isHeld == false) {
            wakeLock?.acquire(24 * 60 * 60 * 1000L)
            Log.i(TAG, "WakeLock acquired")
        }
    }

    private fun releaseWakeLock() {
        if (wakeLock?.isHeld == true) {
            wakeLock?.release()
            Log.i(TAG, "WakeLock released")
        }
        wakeLock = null
    }

    /** With [waited], the start waited for the end of the session before it. */
    private fun handleSystemStart(reason: String, waited: Boolean = false, foregroundRestart: Boolean = false): Int {
        val owesForeground = foregroundRestart || SystemStarts.owesForeground(reason)
        when (systemStarts.onStart(reason, sessionHeld = heldSession.held, stopAsked = disconnecting)) {
            SystemStartArrival.AfterStop -> {
                Log.i(TAG, "System start waits for the session being disconnected")
                if (owesForeground) startForegroundQuietly()
                return ifKilled()
            }
            SystemStartArrival.KeepSession -> {
                Log.i(TAG, "System start over a live session: nothing to do")
                if (owesForeground) startForegroundQuietly()
                return ifKilled()
            }
            SystemStartArrival.Absorbed -> {
                Log.i(TAG, "System start kept the in-flight reason over $reason")
                if (owesForeground) startForegroundQuietly()
                return Service.START_NOT_STICKY
            }
            SystemStartArrival.Raised -> {
                Log.i(TAG, "System start raised the in-flight reason to $reason")
                if (owesForeground) startForegroundQuietly()
                return Service.START_NOT_STICKY
            }
            SystemStartArrival.Begin -> Unit
        }
        if (reason == SystemStarts.REASON_RESTART && !PluginPrefs.takeRestart(this)) {
            Log.w(TAG, "Restarted with no session wanted, or right after a restart that did not last: stopping")
            if (owesForeground) startForegroundQuietly()
            stopWithoutSession()
            return Service.START_NOT_STICKY
        }
        val session = beginSession()
        // A revoke before beginSession() named the old session, so its own stop
        // does nothing here. One after it names this session.
        if (waited && !systemStarts.takeWaiting()) {
            Log.i(TAG, "The start that waited was dropped: stopping")
            stopWithoutSession()
            return Service.START_NOT_STICKY
        }
        val attempt = checkNotNull(systemStarts.attempt)
        resetConnectionState()
        texts = texts ?: PluginPrefs.notificationTexts(this)
        try {
            startAsForeground()
        } catch (t: Throwable) {
            // A restart from the background may not go foreground (Android 12+).
            Log.w(TAG, "System start could not go foreground: ${t.message}")
            stopWithoutSession()
            return Service.START_NOT_STICKY
        }

        if (PluginPrefs.systemStartHandle(this) == null) {
            Log.i(TAG, "System start with no handler registered: stopping")
            stopWithoutSession()
            return Service.START_NOT_STICKY
        }
        // A UI isolate already holds the core's events: the handler runs there.
        if (!GlitchVpnCorePlugin.runSystemStartInUi(attempt)) startSystemStartEngine(attempt)
        // A handler that neither connects nor returns must not hold the
        // service (and, under lockdown, the device's traffic) forever.
        armNoSessionStop(session)
        return Service.START_NOT_STICKY
    }

    private fun armNoSessionStop(session: Long) {
        mainHandler.postDelayed({
            if (sessions.isCurrent(session) && !heldSession.held && instance == this) {
                Log.w(TAG, "System start: no session after 60s, stopping")
                stopWithoutSession()
            }
        }, 60_000)
    }

    private fun handleSystemStartDeclined(attempt: Long?): Int {
        when (systemStarts.onDecline(heldSession.held, attempt)) {
            SystemStartDecline.KeepConnect ->
                Log.i(TAG, "System start decline kept the connect")
            SystemStartDecline.RunAgain -> {
                Log.i(TAG, "System start decline answered a raised reason: running the handler again")
                // The stop armed for the first start would cut this run short, or
                // is already stale if a connect began a new session.
                armNoSessionStop(beginSession())
                attempt?.let(::rerunSystemStartHandler)
            }
            SystemStartDecline.Stop -> {
                Log.i(TAG, "System start declined by the app: stopping")
                stopWithoutSession()
            }
            SystemStartDecline.StopIfIdle -> stopIfIdle()
        }
        return ifKilled()
    }

    // The in-flight handler reads the raised reason, or its decline runs it
    // again. A second engine would race that handler.
    private fun rerunSystemStartHandler(attempt: Long) {
        if (GlitchVpnCorePlugin.runSystemStartInUi(attempt)) {
            // The attempt is the interface's from here.
            destroySystemStartEngine()
            return
        }
        val engine = systemStartEngine
        if (engine == null) {
            startSystemStartEngine(attempt)
            return
        }
        mainHandler.post {
            try {
                channelOf(engine).invokeMethod("runSystemStart", attempt)
            } catch (t: Throwable) {
                Log.w(TAG, "system start re-run failed: ${t.message}")
            }
        }
    }

    private fun startForegroundQuietly() {
        try {
            startAsForeground()
        } catch (t: Throwable) {
            Log.w(TAG, "System start could not go foreground: ${t.message}")
        }
    }

    // The plugin may have asked for it with startForegroundService, which has
    // to be answered with startForeground (see SystemStarts.owesForeground).
    private fun answerRefusedStart() {
        val wasForeground = inForeground
        startForegroundQuietly()
        if (!wasForeground && !heldSession.held) leaveForeground()
        stopIfIdle()
    }

    private fun leaveForeground() {
        inForeground = false
        try { stopForeground(Service.STOP_FOREGROUND_REMOVE) } catch (_: Throwable) {}
        publishPhase()
    }

    // Android keeps the service if a start it has queued since is still to
    // come. That start then runs, or stops the service itself.
    private fun stopAfterLastStart() = stopSelf(lastStartId)

    // A request that came too late can have woken the service for nothing.
    private fun stopIfIdle() {
        if (!inForeground && !heldSession.held) stopAfterLastStart()
    }

    private fun stopWithoutSession() {
        PluginPrefs.forgetSession(this)
        systemStarts.finished()
        endSession()
        destroySystemStartEngine()
        leaveForeground()
        stopAfterLastStart()
    }

    private fun startSystemStartEngine(attempt: Long) {
        if (systemStartEngine != null) return
        systemStartEngine = startHeadlessEngine("glitchVpnCoreSystemStart", listOf(attempt.toString())) ?: run {
            stopWithoutSession()
            return
        }
    }

    // Both headless entries live in the plugin's library. The engine registers
    // the app's plugins too, so a handler can read the app's own storage.
    // [beforeEntry] runs once the engine exists and before its Dart entry,
    // so a done signal during that entry already has somewhere to land.
    private fun startHeadlessEngine(
        entrypoint: String,
        arguments: List<String>,
        beforeEntry: ((FlutterEngine) -> Unit)? = null,
    ): FlutterEngine? {
        var engine: FlutterEngine? = null
        return try {
            val appCtx = applicationContext
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(appCtx)
            loader.ensureInitializationComplete(appCtx, null)
            val created = FlutterEngine(appCtx)
            engine = created
            beforeEntry?.invoke(created)
            created.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(
                    loader.findAppBundlePath(),
                    "package:glitch_vpn_core/glitch_vpn_core.dart",
                    entrypoint
                ),
                arguments,
            )
            engine
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to start the headless engine $entrypoint: ${t.message}")
            try { engine?.destroy() } catch (_: Throwable) {}
            null
        }
    }

    private fun destroySystemStartEngine() {
        val engine = systemStartEngine ?: return
        systemStartEngine = null
        try { engine.destroy() } catch (_: Throwable) {}
    }

    private fun startAsForeground() {
        createNotificationChannel()
        val n = buildNotification(currentPhase(foreground = true))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIF_ID, n)
        }
        inForeground = true
        publishPhase()
    }

    private fun appLabel(): String = applicationInfo.loadLabel(packageManager).toString()

    // Creating an existing channel again renames it, so a change of language
    // reaches the system's settings too.
    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val name = texts?.channel?.ifBlank { null } ?: neutralSessionName ?: appLabel()
        nm.createNotificationChannel(
            NotificationChannel(NOTIF_CHANNEL_ID, name, NotificationManager.IMPORTANCE_LOW)
        )
    }

    // Locale.US keeps a dot decimal separator regardless of device locale.
    private fun humanBytes(b: Long, units: List<String>): String {
        if (b < 1024) return "$b ${units[0]}"
        var v = b / 1024.0
        var i = 1
        while (v >= 1024 && i < units.size - 1) {
            v /= 1024
            i++
        }
        val digits = if (v >= 100) 0 else 1
        return "${String.format(Locale.US, "%.${digits}f", v)} ${units[i]}"
    }

    private fun startTrafficCount() {
        val uid = Process.myUid()
        uidRxAtStart = TrafficStats.getUidRxBytes(uid)
        uidTxAtStart = TrafficStats.getUidTxBytes(uid)
    }

    // The app is outside its own tunnel, so the engine's sockets, proxied and
    // direct alike, count against its uid, with the protocols' overhead and
    // the app's own fetches (subscriptions, geo files) on top. Where the
    // kernel keeps no per-uid figures, the core's proxied-only counts stand in.
    private fun sessionTraffic(coreRx: Long, coreTx: Long): Pair<Long, Long> {
        val uid = Process.myUid()
        val rx = TrafficStats.getUidRxBytes(uid)
        val tx = TrafficStats.getUidTxBytes(uid)
        val unsupported = TrafficStats.UNSUPPORTED.toLong()
        if (unsupported in listOf(rx, tx, uidRxAtStart, uidTxAtStart)) return coreRx to coreTx
        return (rx - uidRxAtStart).coerceAtLeast(0) to (tx - uidTxAtStart).coerceAtLeast(0)
    }

    // Keeps the previous stats line when the read failed (JNI missing) or no
    // engine runs yet.
    private fun applyEngineTraffic(raw: String?) {
        val (coreRx, coreTx, engineLink) = raw?.let(::parseEngineTraffic) ?: return
        link = engineLink
        // A running engine is connected even when the Dart side that would say
        // so is gone.
        markConnected()
        val units = texts?.byteUnits ?: return
        val (rx, tx) = sessionTraffic(coreRx, coreTx)
        statsLine = "↓ ${humanBytes(rx, units)}   ↑ ${humanBytes(tx, units)}"
    }

    private fun markConnected() {
        // An update the old engine's connect sent can arrive after its stop.
        if (heldSession.replacing) return
        if (!connected) {
            connected = true
            switching = false
            connectedSinceMs = System.currentTimeMillis()
            keepRestartedSessionOnceLasted()
        }
        // Not before: while the tunnel stands it is the app's default network.
        if (heldSession.engineStarted()) {
            unbindFromItself()
            followDefaultNetwork(SessionKind.Proxy)
        }
        publishPhase()
    }

    private fun keepRestartedSessionOnceLasted() {
        val session = sessions.current
        mainHandler.postDelayed({
            if (sessions.isCurrent(session) && connected) PluginPrefs.keepRestartedSession(this)
        }, RESTART_LASTED_MS)
    }

    // A clock reading needs no words, so it reads the same in every language.
    private fun formatDuration(ms: Long): String {
        val totalSeconds = ms / 1000
        val hours = totalSeconds / 3600
        val minutes = (totalSeconds % 3600) / 60
        val seconds = totalSeconds % 60
        return if (hours > 0) {
            String.format(Locale.US, "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            String.format(Locale.US, "%02d:%02d", minutes, seconds)
        }
    }

    private fun buildNotification(phase: SessionPhase = Companion.phase): Notification {
        val words = texts
        val caption = words.caption(phase, switching, countryLine, neutralSessionName, ::appLabel)
        val lines = mutableListOf<String>()
        if (phase == SessionPhase.Connected) {
            if (caption.content.isNotBlank() && caption.content != words?.connected) {
                lines.add(caption.content)
            }
            if (statsLine.isNotBlank()) lines.add(statsLine)
            if (connectedSinceMs > 0) {
                lines.add(formatDuration(System.currentTimeMillis() - connectedSinceMs))
            }
        }
        val bigText = lines.joinToString("\n")
        val disconnectAction = words?.disconnectAction.orEmpty()
        val showDisconnectAction =
            phase != SessionPhase.Idle && phase != SessionPhase.Disconnecting && disconnectAction.isNotBlank()

        val disconnectIntent = Intent(this, GlitchVpnService::class.java).apply {
            action = ACTION_DISCONNECT
        }
        val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else PendingIntent.FLAG_UPDATE_CURRENT
        val disconnectPending: PendingIntent =
            PendingIntent.getService(this, 1001, disconnectIntent, piFlags)

        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPending = launchIntent?.let {
            PendingIntent.getActivity(this, 1000, it, piFlags)
        }

        val builder = NotificationCompat.Builder(this, NOTIF_CHANNEL_ID)
            .setContentTitle(caption.title)
            .setContentText(caption.content)
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOnlyAlertOnce(true)
            .setContentIntent(contentPending)
        if (bigText.isNotBlank()) {
            builder.setStyle(NotificationCompat.BigTextStyle().bigText(bigText))
        }
        if (showDisconnectAction) {
            builder.addAction(
                android.R.drawable.ic_menu_close_clear_cancel,
                disconnectAction,
                disconnectPending
            )
        }
        return builder.build()
    }

    private fun sendSessionReady(intent: Intent?, fd: Int?) {
        val data = Bundle().apply {
            putLong(EXTRA_SESSION, sessions.current)
            if (fd != null) putInt(EXTRA_FD, fd)
        }
        sendStartResult(intent, RESULT_SESSION_READY, data)
    }

    private fun sendStartError(intent: Intent?, code: String, message: String) {
        val data = Bundle().apply {
            putString(EXTRA_ERROR_CODE, code)
            putString(EXTRA_ERROR, message)
        }
        sendStartResult(intent, RESULT_SESSION_ERROR, data)
        Log.e(TAG, "Session start failed: $code ($message)")
    }

    private fun sendStartResult(intent: Intent?, code: Int, data: Bundle) {
        val rr = if (Build.VERSION.SDK_INT >= 33) {
            intent?.getParcelableExtra(EXTRA_RESULT_RECEIVER, android.os.ResultReceiver::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent?.getParcelableExtra(EXTRA_RESULT_RECEIVER)
        }
        rr?.send(code, data)
    }

    private fun startKeepAliveUpdates() {
        val power = getSystemService(Context.POWER_SERVICE) as PowerManager
        fun interval() = if (power.isInteractive) INTERACTIVE_POLL_MS else SCREEN_OFF_POLL_MS
        val runnable = object : Runnable {
            override fun run() {
                val tick = this
                val wasConnected = connected
                val swapRevision = heldSession.notificationSwapRevision
                val reading = coreCalls.callIfIdle(::nativeEngineTraffic) { raw ->
                    mainHandler.post {
                        // Not the session: keep-alive ends at disconnecting,
                        // before the session does.
                        if (keepAliveRunnable !== tick || swapRevision != heldSession.notificationSwapRevision) return@post
                        if (heldSession.shouldFinalize(
                            traffic = raw,
                            wasConnected = wasConnected,
                            hasDartOwner = GlitchVpnCorePlugin.openerIsUp,
                            startAgeMs = SystemClock.elapsedRealtime() - sessionStartedAtMs,
                        )) {
                            handleActionFinalize()
                            return@post
                        }
                        applyEngineTraffic(raw)
                        refreshNotification()
                    }
                }
                // The read still running from an earlier tick: the clock moves on.
                if (!reading) refreshNotification()
                mainHandler.postDelayed(this, interval())
            }
        }
        keepAliveRunnable = runnable
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (keepAliveRunnable !== runnable) return
                mainHandler.removeCallbacks(runnable)
                if (intent.action == Intent.ACTION_SCREEN_ON) mainHandler.post(runnable)
                else mainHandler.postDelayed(runnable, interval())
            }
        }
        val screenChanges = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, screenChanges, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(receiver, screenChanges)
        }
        screenReceiver = receiver
        mainHandler.postDelayed(runnable, interval())
    }

    private fun refreshNotification(renameChannel: Boolean = false) {
        try {
            if (renameChannel) createNotificationChannel()
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIF_ID, buildNotification())
        } catch (t: Throwable) {
            Log.w(TAG, "Notification update failed: ${t.message}")
        }
    }

    private fun stopKeepAliveUpdates() {
        keepAliveRunnable?.let { mainHandler.removeCallbacks(it) }
        keepAliveRunnable = null
        screenReceiver?.let(::unregisterReceiver)
        screenReceiver = null
    }

    private fun allowsSession(kind: SessionKind): Boolean =
        systemStarts.allowsConnect(kind, heldSession.kind, alwaysOnState()?.first)

    private fun handleActionStart(intent: Intent?, kind: SessionKind): Int {
        val attempt = intent.systemStartAttempt()
        if (attempt != null && !systemStarts.isCurrent(attempt)) {
            sendStartError(intent, SYSTEM_START_CANCELLED, "Android system start was cancelled")
            answerRefusedStart()
            return ifKilled()
        }
        if (!allowsSession(kind)) {
            sendStartError(intent, "ALWAYS_ON_REQUIRES_VPN", "Android always-on requires a VPN tunnel")
            answerRefusedStart()
            return ifKilled()
        }
        // Another engine opens the session. Whatever the system start's isolate
        // held or was about to open is over, and so nothing about this session
        // can pass for the outcome of that start.
        if (attempt == null && systemStartEngine != null) {
            destroySystemStartEngine()
            systemStarts.finished()
        }
        when {
            disconnectAsked -> PluginPrefs.forgetSession(this)
            attempt == null || !isRestart(attempt) -> PluginPrefs.openingSession()
        }
        acquireWakeLock()
        systemStarts.connectBegan()
        beginSession()
        resetConnectionState(switching = switching && heldSession.replacing)
        NotificationTexts.fromBundle(intent?.getBundleExtra(EXTRA_NOTIFICATION_TEXTS))?.let {
            texts = it
            PluginPrefs.setNotificationTexts(this, it)
        }
        try {
            startAsForeground()
        } catch (e: RuntimeException) {
            if (!e.foregroundStartNotAllowed()) throw e
            releaseHeldSession()
            sendStartError(intent, FOREGROUND_SERVICE_START_NOT_ALLOWED, "Android refused the foreground service start")
            stopWithoutSession()
            return Service.START_NOT_STICKY
        }

        return when (kind) {
            SessionKind.Tunnel -> establishTunnel(intent)
            SessionKind.Proxy -> holdSession(intent, SessionKind.Proxy)
        }
    }

    private fun wantedInterface(intent: Intent?): TunnelInterface = interfaceFrom(
        addresses = intent?.getStringArrayExtra(EXTRA_ADDRESSES)?.toList(),
        routes = intent?.getStringArrayExtra(EXTRA_ROUTES)?.toList(),
        dns = intent?.getStringArrayExtra(EXTRA_DNS),
        mtu = intent?.getIntExtra(EXTRA_MTU, DEFAULT_TUN_MTU) ?: DEFAULT_TUN_MTU,
        splitType = intent?.getStringExtra(EXTRA_SPLIT_TYPE),
        splitApps = intent?.getStringArrayExtra(EXTRA_SPLIT_APPS).orEmpty().toList(),
    )

    private fun armSessionGuard(
        swapId: String,
        addresses: List<String>?,
        routes: List<String>?,
        dns: Array<String>?,
        mtu: Int,
        splitType: String?,
        splitApps: List<String>,
        awaited: () -> Boolean,
        answer: (Boolean) -> Unit,
    ) {
        if (!bindCoreCalls()) return answer(false)
        val session = sessions.current
        sessionGuards.arm(swapId, session, { mainHandler.post(it) }, awaited, answer) {
            heldSession.standsFor(interfaceFrom(addresses, routes, dns, mtu, splitType, splitApps)) &&
                sessions.isCurrent(session) && !disconnecting && instance === this
        }
    }

    private fun interfaceFrom(
        addresses: List<String>?,
        routes: List<String>?,
        dns: Array<String>?,
        mtu: Int,
        splitType: String?,
        splitApps: List<String>,
    ): TunnelInterface {
        val apps = appRouting(
            splitType,
            splitApps,
            packageName,
            uidOf = {
                try { packageManager.getApplicationInfo(it, 0).uid }
                catch (_: PackageManager.NameNotFoundException) { null }
            },
        )
        return TunnelInterface(
            addresses = addresses ?: listOf("198.18.0.1/30"),
            routes = routes ?: listOf("0.0.0.0/0", "198.18.0.2/32"),
            dnsServers = interfaceDns(dns),
            mtu = mtu,
            apps = apps,
        )
    }

    private fun establishTunnel(intent: Intent?): Int {
        return try {
            val wanted = wantedInterface(intent)
            if (intent?.getStringExtra(EXTRA_SPLIT_TYPE).isWhitelist() && !wanted.apps.onlyListed) {
                Log.w(TAG, "Whitelist has no eligible app; routing every app but this one")
            }
            val engineEnded = intent?.getBooleanExtra(EXTRA_ENGINE_ENDED, false) == true
            // Go owns a dup. Keep the service's descriptor open through establish()
            // so Android can move the routes before holdSession closes it.
            val pfd = heldSession.prepareTunnel(wanted, engineEnded) {
                val builder = builderFor(wanted)
                wanted.apps.establish(
                    currentRouting = { wantedInterface(intent).apps },
                    addRule = { app, onlyListed ->
                        if (onlyListed) builder.addAllowedApplication(app)
                        else builder.addDisallowedApplication(app)
                    },
                    open = builder::establish,
                )
            }
            if (pfd == null) {
                releaseHeldSession()
                sendStartError(intent, "TUN_ERROR", "establish() returned null")
                stopWithoutSession()
                Service.START_NOT_STICKY
            } else {
                holdSession(intent, SessionKind.Tunnel, pfd, wanted)
            }
        } catch (t: Throwable) {
            releaseHeldSession()
            sendStartError(intent, "TUN_ERROR", "Failed to establish TUN: ${t.message}")
            stopWithoutSession()
            Service.START_NOT_STICKY
        }
    }

    private fun builderFor(wanted: TunnelInterface): Builder {
        val builder = Builder()
        // The system's VPN settings show the session name.
        builder.setSession(neutralSessionName ?: texts?.title?.ifBlank { null } ?: appLabel())
        builder.setMtu(wanted.mtu)

        for (server in wanted.dnsServers) {
            try { builder.addDnsServer(server) } catch (_: Throwable) {}
        }

        // A family with no route here is blocked by Android; allowFamily
        // would let it bypass the tunnel instead.
        for (addr in wanted.addresses) {
            val (ip, prefix) = splitCidr(addr) ?: continue
            try { builder.addAddress(ip, prefix) } catch (e: Throwable) {
                Log.e(TAG, "addAddress $addr failed: ${e.message}")
            }
        }
        for (route in wanted.routes) {
            val (ip, prefix) = splitCidr(route) ?: continue
            try { builder.addRoute(ip, prefix) } catch (e: Throwable) {
                Log.e(TAG, "addRoute $route failed: ${e.message}")
            }
        }
        return builder
    }

    private fun holdSession(
        intent: Intent?,
        kind: SessionKind,
        pfd: ParcelFileDescriptor? = null,
        builtFrom: TunnelInterface? = null,
    ): Int {
        val fd = pfd?.fd
        if (heldSession.kind != kind) stopFollowingDefaultNetwork()
        heldSession.hold(kind, pfd, builtFrom)
        PluginPrefs.sessionHeld(this)
        if (kind == SessionKind.Tunnel) bindToItself()
        finalized = false
        sessionStartedAtMs = SystemClock.elapsedRealtime()
        startTrafficCount()
        stopKeepAliveUpdates()
        startKeepAliveUpdates()
        if (kind == SessionKind.Tunnel || !heldSession.hasInterface) followDefaultNetwork(kind)
        sendSessionReady(intent, fd)
        return Service.START_STICKY
    }

    private fun releaseHeldSession() {
        PluginPrefs.forgetSession(this)
        stopFollowingDefaultNetwork()
        letGoOfSession()
        systemStarts.connectEnded()
    }

    private fun letGoOfSession() {
        unbindFromItself()
        heldSession.release()
    }

    // When a process dies, its tunnel closes before Android handles the death,
    // and the system lets go of its own binding. If that is the last one with
    // this intent, the service is detached from the process: never restarted,
    // its notification left up. A second binding with an equal intent keeps
    // it in place, and Android restarts it like any sticky service. Flags 0:
    // the binding does not keep the service up.
    private fun bindToItself() {
        if (boundToItself) return
        boundToItself = true
        val same = Intent(SERVICE_INTERFACE).setClass(this, GlitchVpnService::class.java)
        if (!bindService(same, ownBinding, 0)) Log.w(TAG, "The service could not bind to itself")
    }

    // Android wants the unbind after a refused bind too.
    private fun unbindFromItself() {
        if (!boundToItself) return
        boundToItself = false
        try {
            unbindService(ownBinding)
        } catch (e: RuntimeException) {
            // The end of a session has more to let go of than this.
            Log.w(TAG, "The service could not unbind from itself: ${e.message}")
        }
    }

    private fun beginReplace(session: Long?) {
        if (!sessions.isEndedBy(session) || !heldSession.held || disconnecting || finalized) return
        heldSession.beginReplace()
        sessionGuards.clear()
        stopKeepAliveUpdates()
        resetConnectionState(switching = true)
        publishPhase()
        refreshNotification()
        // The isolate that asked can be gone before its start arrives.
        val replaced = sessions.current
        mainHandler.postDelayed({
            if (sessions.isCurrent(replaced) && heldSession.replacing) {
                Log.w(TAG, "No session took the place of the stopped one: finalizing")
                stopEngineOf(replaced)
                handleActionFinalize()
            }
        }, REPLACE_LIMIT_MS)
    }

    // Below 24 there is no default-network callback; the core's liveness
    // reset covers those devices.
    private fun followDefaultNetwork(kind: SessionKind) {
        val registration = networkFollowRegistration(kind, Build.VERSION.SDK_INT)
        if (registration == NetworkFollowRegistration.Unavailable) return
        if (defaultNetworkCallback != null) {
            // An interface just established has no underlying networks set. One
            // callback stays registered.
            networkFollow?.engineReplaced()
            applyUnderlyingNetworks(followedNetwork?.let { arrayOf(it) })
            return
        }
        val follow = DefaultNetworkFollow<Network>(
            schedule = { delayMs, action ->
                val posted = Runnable { action() }
                mainHandler.postDelayed(posted, delayMs)
                val cancel: () -> Unit = { mainHandler.removeCallbacks(posted) }
                cancel
            },
            reset = { network ->
                notifyUnderlying(NetworkFollowEvent.Reset(networkHandleOf(network), transportOf(network)).toCoreCall())
            },
            trace = { notice, network ->
                notifyUnderlying(NetworkFollowEvent.Trace(notice, networkHandleOf(network)).toCoreCall())
            },
            onChange = { network ->
                notifyUnderlying(NetworkFollowEvent.Change(networkHandleOf(network), transportOf(network)).toCoreCall())
            },
        )
        // Reports are handled on the main thread, where every stop runs, in the
        // order they arrive; below Android 8 they arrive on the connectivity
        // thread and are posted over. A report from a callback since
        // unregistered belongs to a session that is gone, and is dropped.
        val callback = object : ConnectivityManager.NetworkCallback() {
            private fun onMain(report: () -> Unit) {
                val current = { if (defaultNetworkCallback === this) report() }
                if (Looper.myLooper() === mainHandler.looper) current() else mainHandler.post { current() }
            }

            // A new default network always arrives here first; capability and
            // link changes of the same network do not move it.
            override fun onAvailable(network: Network) {
                onMain { onDefaultNetwork(network) }
            }

            override fun onLost(network: Network) {
                onMain { onDefaultNetworkLost(network) }
            }

            // A request the system cannot keep is released on its side.
            override fun onUnavailable() {
                onMain {
                    Log.w(TAG, "default network unavailable: no longer followed")
                    stopFollowingDefaultNetwork()
                }
            }
        }
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        if (cm == null) {
            Log.w(TAG, "default network callback not registered: no connectivity manager")
            return
        }
        // From Android 9 the default-network callback hands a VPN app its own
        // VPN, even when its process is outside the tunnel: a request that
        // leaves VPNs out names the network beneath.
        val beneath = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .build()
        try {
            when (registration) {
                NetworkFollowRegistration.BestNonVpn ->
                    cm.registerBestMatchingNetworkCallback(beneath, callback, mainHandler)
                NetworkFollowRegistration.RequestNonVpn ->
                    cm.requestNetwork(beneath, callback, mainHandler)
                NetworkFollowRegistration.DefaultOnHandler ->
                    cm.registerDefaultNetworkCallback(callback, mainHandler)
                NetworkFollowRegistration.Default -> cm.registerDefaultNetworkCallback(callback)
                NetworkFollowRegistration.Unavailable -> return
            }
        } catch (t: Throwable) {
            Log.w(TAG, "default network callback not registered: ${t.message}")
            return
        }
        networkFollow = follow
        defaultNetworkCallback = callback
    }

    private fun onDefaultNetwork(network: Network) {
        if (networkFollow?.onDefault(network) != UnderlyingNetworks.Set) return
        followedNetwork = network
        applyUnderlyingNetworks(arrayOf(network))
    }

    private fun onDefaultNetworkLost(network: Network) {
        val call = lossNotice(networkFollow?.onLost(network), networkHandleOf(network)) ?: return
        followedNetwork = null
        applyUnderlyingNetworks(null)
        notifyUnderlying(call)
    }

    private fun notifyUnderlying(call: UnderlyingCall) {
        try {
            nativeEngineUnderlyingNetwork(call.transport, call.networkId, call.notice, call.exportReset())
        } catch (t: Throwable) {
            Log.w(TAG, "underlying network notice failed: ${t.message}")
        }
    }

    private fun networkHandleOf(network: Network): Long {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return 0L
        return network.networkHandle
    }

    // A failed read names no transport, same as null capabilities. The reset
    // still runs.
    private fun transportOf(network: Network): UnderlyingTransport? {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return null
        val caps = try {
            cm.getNetworkCapabilities(network)
        } catch (t: Throwable) {
            Log.w(TAG, "network capabilities failed: ${t.message}")
            return null
        } ?: return null
        return underlyingTransport { caps.hasTransport(it) }
    }

    private fun applyUnderlyingNetworks(networks: Array<Network>?) {
        if (!heldSession.hasInterface || Build.VERSION.SDK_INT < Build.VERSION_CODES.LOLLIPOP_MR1) return
        try {
            setUnderlyingNetworks(networks)
        } catch (t: Throwable) {
            Log.w(TAG, "setUnderlyingNetworks failed: ${t.message}")
        }
    }

    private fun stopFollowingDefaultNetwork() {
        networkFollow?.stop()
        networkFollow = null
        followedNetwork = null
        val callback = defaultNetworkCallback ?: return
        defaultNetworkCallback = null
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            cm.unregisterNetworkCallback(callback)
        } catch (t: Throwable) {
            // unregisterNetworkCallback throws when the callback is not registered.
            Log.w(TAG, "default network callback unregister: ${t.message}")
        }
    }

    private fun showDisconnecting() {
        sessionGuards.clear()
        disconnecting = true
        switching = false
        stopKeepAliveUpdates()
        publishPhase()
        if (inForeground) refreshNotification()
    }

    // Dart's own disconnect: the engine stop is already under way there.
    private fun handleActionDisconnecting(): Int {
        if (finalized) {
            stopIfIdle()
            return Service.START_NOT_STICKY
        }
        showDisconnecting()
        finalizeIfStuck("ACTION_DISCONNECTING", 15_000)
        return Service.START_NOT_STICKY
    }

    // The isolate that was to stop the engine can be gone, and closing the
    // interface here does not end one: the core holds its own copy.
    private fun stopEngineOf(session: Long) = coreCalls.callInTurn { stopInCore(session) }

    // Safety net: if ACTION_FINALIZE never arrives (race/crash), self-finalize.
    // A session's limit only moves nearer: a revoke's stays when the
    // Disconnecting it brings arrives.
    private fun finalizeIfStuck(source: String, delayMs: Long) {
        val session = sessions.current
        val atMs = SystemClock.elapsedRealtime() + delayMs
        stuckDisconnect?.let { if (it.session == session && it.atMs <= atMs) return }
        dropStuckDisconnect()
        val callback = Runnable {
            if (sessions.isCurrent(session) && disconnecting && !finalized) {
                Log.w(TAG, "Safety timeout: forcing finalize after $source")
                stopEngineOf(session)
                handleActionFinalize()
            }
        }
        stuckDisconnect = StuckDisconnect(session, atMs, callback)
        mainHandler.postDelayed(callback, delayMs)
    }

    private fun dropStuckDisconnect() {
        stuckDisconnect?.let { mainHandler.removeCallbacks(it.finalize) }
        stuckDisconnect = null
    }

    // "ip/prefix", or a bare ip read as a single host.
    private fun splitCidr(cidr: String): Pair<String, Int>? {
        val parts = cidr.trim().split("/")
        val ip = parts[0].ifBlank { return null }
        val prefix = parts.getOrNull(1)?.toIntOrNull() ?: if (ip.contains(':')) 128 else 32
        return ip to prefix
    }

    private fun beginSession(): Long {
        sessionGuards.clear()
        val session = sessions.begin()
        revokeWatches.cancelUnless(session)
        return session
    }

    private fun endSession() {
        sessionGuards.clear()
        switching = false
        val ended = sessions.current
        sessions.end()
        revokeWatches.cancelUnless(ended)
    }

    private fun cancelSystemStart(source: String? = null): Boolean {
        val attempt = systemStarts.cancelPending(heldSession.held) ?: return false
        val engine = systemStartEngine
        val listener = source?.let { disconnectListener(GlitchVpnCorePlugin.isUiAttached(), engine != null) }
        if (engine != null) {
            // Let the old handler receive its cancellation after the service stops.
            systemStartEngine = null
            GlitchVpnCorePlugin.chooseCoreListener()
            val timeout = Runnable { destroyCancelledSystemStartEngine(attempt) }
            cancelledSystemStartEngines[attempt] = CancelledSystemStartEngine(
                engine, timeout, disconnectDone = listener != DisconnectListener.SystemStart,
            )
            headlessHandler.postDelayed(timeout, 60_000)
        }
        showDisconnecting()
        stopWithoutSession()
        if (source != null) {
            val message = mapOf("source" to source, "cancelledSystemStart" to attempt)
            when (listener) {
                DisconnectListener.Interface -> GlitchVpnCorePlugin.notifyDisconnectPressed(message)
                DisconnectListener.SystemStart ->
                    engine?.let { channelOf(it).invokeMethod("onDisconnectPressed", message) }
                // The start ran in an interface that has gone since.
                DisconnectListener.Headless -> startHeadlessDisconnect(source, listOf("systemStart", "$attempt"))
                null -> Unit
            }
        }
        return true
    }

    private fun requestCoreDisconnect(
        source: String,
        disconnectSource: String,
        safetyDelayMs: Long,
        session: Long,
    ): Int {
        // A second revoke or Disconnect of this session must not call the
        // handler. A session that has already ended must not stop the next.
        if (sessionStops.claim(session, disconnectSource) == null) {
            stopIfIdle()
            return Service.START_NOT_STICKY
        }
        cancelRevokeWatch()
        Log.i(TAG, "$source received: $disconnectSource")
        if (cancelSystemStart(disconnectSource)) return Service.START_NOT_STICKY
        if (!heldSession.held && !inForeground) {
            stopAfterLastStart()
            return Service.START_NOT_STICKY
        }
        showDisconnecting()
        // Signal Dart/UI only - do not close the PFD here.
        GlitchVpnCorePlugin.notifyDisconnectPressed(disconnectSource)

        // If the UI is attached (Dart is running), the notifyDisconnectPressed
        // channel above already drove the disconnect. Do NOT start the headless
        // engine then - it's heavy, blocks the main thread, and causes an ANR.
        val sessionEngine = systemStartEngine
        when (disconnectListener(GlitchVpnCorePlugin.isUiAttached(), sessionEngine != null)) {
            DisconnectListener.Interface ->
                Log.i(TAG, "UI attached -> skipping headless disconnect to avoid ANR")
            // The isolate that connected is still listening: it disconnects.
            // From here its engine is the handler's, which finishes after the
            // session has gone, and it can start nothing more.
            DisconnectListener.SystemStart -> sessionEngine?.let {
                Log.i(TAG, "UI detached -> system-start engine disconnects")
                systemStartEngine = null
                systemStarts.finished()
                holdHeadlessEngine(headlessDisconnect.adopt(), it)
                channelOf(it).invokeMethod(
                    "onDisconnectPressed",
                    mapOf("source" to disconnectSource, "session" to session),
                )
            }
            DisconnectListener.Headless -> {
                Log.i(TAG, "UI detached -> starting headless disconnect")
                startHeadlessDisconnect(disconnectSource, listOf("session", "$session"))
            }
        }

        finalizeIfStuck(source, safetyDelayMs)

        return Service.START_NOT_STICKY
    }

    private fun handleActionDisconnect(): Int {
        PluginPrefs.forgetSession(this)
        systemStarts.dropWaiting()
        return requestCoreDisconnect(
            "ACTION_DISCONNECT",
            DisconnectSource.NOTIFICATION,
            15_000,
            sessions.current,
        )
    }

    override fun onRevoke() {
        // Binder thread. The session Android revoked is the one current now,
        // not the one current when the post runs: a new tunnel may have started.
        // That one stores for itself that it is wanted.
        // The start under way comes first: storing takes time, and a connect
        // meanwhile would take the VPN back.
        systemStarts.vpnRevoked()
        if (heldSession.shouldHandleRevoke()) PluginPrefs.forgetSession(this)
        heldSession.interfaceRevoked()
        sessionGuards.clear()
        val session = sessions.current
        mainHandler.post { disconnectForRevoke(session) }
    }

    // Another VPN can become the default a moment after the revoke. One that
    // excludes this app never shows up, so the wait reports revoked.
    private fun disconnectForRevoke(session: Long) {
        if (!sessions.isCurrent(session) || !heldSession.shouldHandleRevoke()) return
        Log.w(TAG, "VPN revoked by Android; requesting core disconnect")
        stopFollowingDefaultNetwork()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            requestCoreDisconnect("onRevoke", DisconnectSource.REVOKED, 5_000, session)
            return
        }
        // A watch for this session stays. One for another session is replaced.
        var created: RevokeWatch? = null
        val started = revokeWatches.start(session) {
            RevokeWatch(
                schedule = { delayMs, action ->
                    val posted = Runnable { action() }
                    mainHandler.postDelayed(posted, delayMs)
                    val cancel: () -> Unit = { mainHandler.removeCallbacks(posted) }
                    cancel
                },
                vpnIsDefault = { defaultIsVpn() },
                onSource = { source ->
                    // A timer for a tunnel that has already ended must not stop the next one.
                    val current = sessions.isCurrent(session)
                    created?.let { revokeWatches.finished(it) }
                    if (!current) return@RevokeWatch
                    requestCoreDisconnect("onRevoke", source, 5_000, session)
                },
            ).also { created = it }
        } ?: return
        started.start()
    }

    private fun defaultIsVpn(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        return try {
            val network = cm.activeNetwork ?: return false
            val caps = cm.getNetworkCapabilities(network) ?: return false
            networkIsVpn { caps.hasTransport(it) }
        } catch (t: Throwable) {
            Log.w(TAG, "revoke vpn check: ${t.message}")
            false
        }
    }

    private fun cancelRevokeWatch() {
        revokeWatches.stop()
    }

    // [ended] is what the Disconnect ends, as the Dart entry reads it.
    private fun startHeadlessDisconnect(disconnectSource: String, ended: List<String>) {
        val id = headlessDisconnect.begin()
        if (id == null) {
            Log.i(TAG, "Headless engine already running")
            return
        }
        GlitchVpnCorePlugin.noteHeadlessDisconnectSource(disconnectSource)
        // Finalize only opens the gate. This engine stays until its entry
        // point reports done, so the handler can finish after the core's
        // stop. A request that arrives while it is still up starts another;
        // each one is destroyed by its own done signal or this timer.
        val engine = startHeadlessEngine("glitchVpnCoreBackgroundDisconnect", ended) {
            holdHeadlessEngine(id, it)
        }
        if (engine == null) {
            if (headlessEngines.containsKey(id)) {
                destroyHeadlessEngine(id, fromBackstop = true)
            } else {
                headlessDisconnect.backstop(id)
            }
            return
        }
    }

    private fun holdHeadlessEngine(id: Int, engine: FlutterEngine) {
        headlessEngines[id] = engine
        headlessMessengers[engine.dartExecutor] = id
        val timeout = Runnable { destroyHeadlessEngine(id, fromBackstop = true) }
        headlessTimeouts[id] = timeout
        // The handler's 8 s and the core's stop report's 15 s come first.
        headlessHandler.postDelayed(timeout, 30_000)
    }

    private fun markHeadlessDisconnectFinished() {
        headlessDisconnect.finished()
    }

    private fun showConnectionNotification(
        session: Long?,
        phase: String,
        swapRevision: Long?,
        clearCountry: Boolean,
    ) {
        if (!sessions.isEndedBy(session) || !heldSession.held || heldSession.replacing || disconnecting || finalized) {
            return
        }
        if (phase == "switched") {
            if (!heldSession.confirmNotificationSwitch(swapRevision)) return
            connectedSinceMs = System.currentTimeMillis()
            startTrafficCount()
            statsLine = ""
            link = null
            if (clearCountry) countryLine = ""
        }
        switching = phase == "switching"
        if (phase == "connected" || phase == "switched") markConnected()
        // The interface can be the one that hears the core. The isolate that
        // opened this session then has no other word of its start.
        if (phase == "connected") systemStartEngine?.let { channelOf(it).invokeMethod("sessionConnected", null) }
        if (inForeground) refreshNotification()
    }

    private fun handleActionUpdate(intent: Intent?): Int {
        // Ignore updates after disconnect - prevents race where a buffered stats update
        // re-creates the notification after ACTION_FINALIZE took it down.
        if (disconnecting || finalized || !heldSession.held) {
            if (!inForeground) stopAfterLastStart()
            Log.i(TAG, "Ignoring ACTION_UPDATE: disconnecting=$disconnecting finalized=$finalized")
            return Service.START_NOT_STICKY
        }

        val newTexts = NotificationTexts.fromBundle(intent?.getBundleExtra(EXTRA_NOTIFICATION_TEXTS))
        if (newTexts != null) {
            texts = newTexts
            PluginPrefs.setNotificationTexts(this, newTexts)
            createNotificationChannel()
        }
        intent?.getStringExtra(EXTRA_COUNTRY_LINE)?.let { countryLine = it }
        refreshNotification()
        return Service.START_STICKY
    }

    // Without [coreStopped] an engine may still run: a refused stop, or one past
    // its limit. A start that waits is dropped then.
    private fun handleActionFinalize(coreStopped: Boolean = false): Int {
        Log.i(TAG, "ACTION_FINALIZE received -> clearing state")
        if (inForeground || heldSession.held) showDisconnecting()
        PluginPrefs.forgetSession(this)
        val startNext = systemStarts.sessionEnded(coreStopped)
        endSession()
        stopFollowingDefaultNetwork()
        dropStuckDisconnect()
        stopKeepAliveUpdates()
        finalized = true
        
        releaseWakeLock()

        letGoOfSession()

        // Android may refuse a way back into the foreground.
        if (!startNext) leaveForeground()
        destroySystemStartEngine()
        GlitchVpnCorePlugin.tellSessionEnded()
        markHeadlessDisconnectFinished()
        if (startNext) return handleSystemStart(SystemStarts.REASON_QUICK_ACTION, waited = true)
        stopAfterLastStart()
        return Service.START_NOT_STICKY
    }

    override fun onDestroy() {
        super.onDestroy()
        cancelRevokeWatch()
        stopFollowingDefaultNetwork()
        systemStarts.finished()
        endSession()
        dropStuckDisconnect()
        destroySystemStartEngine()
        markHeadlessDisconnectFinished()
        stopKeepAliveUpdates()
        releaseWakeLock()
        Log.i(TAG, "onDestroy finalized=$finalized")
        letGoOfSession()
        if (instance == this) {
            PluginPrefs.serviceDestroyed(this)
            instance = null
            inForeground = false
            disconnecting = false
            publishPhase(stopped = true)
        }
    }
}
