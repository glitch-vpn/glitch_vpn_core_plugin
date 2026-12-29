package com.glitch_vpn.core

import android.app.Activity
import android.app.ActivityManager
import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Uri
import android.os.PowerManager
import android.provider.Settings
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.util.Log
import androidx.annotation.VisibleForTesting
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class GlitchVpnCorePlugin : FlutterPlugin, MethodCallHandler, ActivityAware {

    companion object {
        const val CHANNEL_NAME = "glitch_vpn_core"
        private const val NETWORK_BLOCKED_CHANNEL = "$CHANNEL_NAME/network_blocked"
        private const val NOTIF_PERMISSION = "android.permission.POST_NOTIFICATIONS"
        private const val NOTIF_REQ_CODE = 8123
        private const val NOTIF_ONLY_REQ_CODE = 8124
        private const val PERM_ONLY_VPN_REQ_CODE = 40020
        private const val TAG = "GlitchVpnCorePlugin"

        @Volatile private var primaryChannel: MethodChannel? = null
        @Volatile private var appContext: Context? = null

        // The plugin of the engine that shows the app's activity.
        @Volatile private var activityHost: GlitchVpnCorePlugin? = null
        private val activity: Activity? get() = activityHost?.attachedActivity

        @VisibleForTesting
        internal var sendCoreEventsTo: (port: Long) -> Unit = { GlitchVpnService.nativeSendEventsTo(it) }

        private val coreListener = CoreListener<GlitchVpnCorePlugin>(
            claim = { it.claim },
            send = { sendCoreEventsTo(it) },
        )
        private var timesShown = 0

        // Opened the session the service was asked for last.
        private var opener: GlitchVpnCorePlugin? = null

        /** The isolate that opened the session is there to start its engine or let it go. */
        internal val openerIsUp: Boolean get() = opener != null

        /** Any isolate can hold the session, or wait for its end, that another heard. */
        internal fun tellSessionEnded() =
            coreListener.engines.forEach { it.instanceChannel?.invokeMethod("sessionEnded", null) }

        /** For a system start's engine that is no longer one. */
        internal fun chooseCoreListener() = coreListener.choose()

        private val reqCode = AtomicInteger(40010)

        @Volatile private var pendingTunnel: TunnelRequest? = null
        @Volatile private var pendingResult: Result? = null

        // The headless entry has no method-call argument, so it reads this.
        // Set only once that entry is actually started, so a later request
        // that the open engine skips does not rewrite the source it is handling.
        @Volatile private var headlessDisconnectSource: String = DisconnectSource.NOTIFICATION

        fun noteHeadlessDisconnectSource(source: String) {
            headlessDisconnectSource = source
        }

        /** Called from the service - forward to Dart on the UI thread. */
        fun notifyDisconnectPressed(message: Any) {
            val ch = primaryChannel ?: return
            Handler(Looper.getMainLooper()).post {
                Log.i(TAG, "notifyDisconnectPressed -> invokeMethod(onDisconnectPressed)")
                ch.invokeMethod("onDisconnectPressed", message)
            }
        }

        /** Hands a system start to the UI isolate; false when there is none. */
        fun runSystemStartInUi(attempt: Long): Boolean {
            if (!isUiAttached()) return false
            val ch = primaryChannel ?: return false
            Handler(Looper.getMainLooper()).post { ch.invokeMethod("runSystemStart", attempt) }
            return true
        }

        fun isUiAttached(): Boolean {
            return (primaryChannel != null && attachedCount > 0)
        }

        @Volatile private var attachedCount: Int = 0
    }

    @Volatile private var attachedActivity: Activity? = null

    // Kept when the activity goes: this engine still outranks the handlers'.
    private var shownAt = 0
    private val claim: Int
        get() = coreClaim(shownAt, systemStart = GlitchVpnService.runsSystemStart(messenger))
    private val permissionOnlyConsent = ConsentRequest<Result>()
    private val connectConsent = ConsentRequest<ConnectConsent>()

    // A headless engine has no activity: its dialog opens over the app's, and
    // the plugin there holds the request.
    private val consentHost: GlitchVpnCorePlugin? get() = if (attachedActivity != null) this else activityHost
    @Volatile private var permissionOnlyConsentAt = 0L
    @Volatile private var connectConsentAt = 0L

    private val bgExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private fun loadInstalledApps(offset: Int, limit: Int?, launchableOnly: Boolean, query: String?): Map<String, Any> {
        val ctx = appContext ?: return emptyMap()
        return installedAppsPage(
            PackageManagerIndex(ctx.packageManager),
            ctx.packageName,
            offset,
            limit,
            launchableOnly,
            query,
        )
    }

    private fun loadAppLabels(packages: List<Any?>): Map<String, String> {
        val ctx = appContext ?: return emptyMap()
        return installedAppLabels(PackageManagerIndex(ctx.packageManager), ctx.packageName, packages)
    }

    private fun loadAppIcons(packages: List<String>): Map<String, ByteArray> {
        val ctx = appContext ?: return emptyMap()
        val pm = ctx.packageManager
        val out = HashMap<String, ByteArray>(packages.size)
        for (pkg in packages) {
            try {
                val d = pm.getApplicationIcon(pkg)
                val bmp = when (d) {
                    is android.graphics.drawable.BitmapDrawable -> d.bitmap
                    else -> {
                        val size = (48 * ctx.resources.displayMetrics.density).toInt().coerceAtLeast(48)
                        val b = android.graphics.Bitmap.createBitmap(size, size, android.graphics.Bitmap.Config.ARGB_8888)
                        val c = android.graphics.Canvas(b)
                        d.setBounds(0, 0, c.width, c.height)
                        d.draw(c)
                        b
                    }
                }
                val bos = java.io.ByteArrayOutputStream()
                bmp.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, bos)
                out[pkg] = bos.toByteArray()
            } catch (_: Throwable) {
                // ignore
            }
        }
        return out
    }
    private var instanceChannel: MethodChannel? = null
    private var networkBlockedChannel: EventChannel? = null
    private var networkBlockedStream: NetworkBlockedStream? = null
    private var messenger: BinaryMessenger? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        if (appContext == null) {
            appContext = binding.applicationContext
        }
        messenger = binding.binaryMessenger
        instanceChannel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME)
        instanceChannel?.setMethodCallHandler(this)
        val blocked = NetworkBlockedStream(binding.applicationContext)
        networkBlockedStream = blocked
        networkBlockedChannel = EventChannel(binding.binaryMessenger, NETWORK_BLOCKED_CHANNEL).also {
            it.setStreamHandler(blocked)
        }
        attachedCount += 1
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        // An activity recreated with a new engine leaves nobody here to answer.
        dropConsentRequests()
        attachedCount = (attachedCount - 1).coerceAtLeast(0)
        if (primaryChannel != null && primaryChannel == instanceChannel) {
            primaryChannel = null
        }
        coreListener.gone(this)
        if (opener === this) opener = null
        instanceChannel?.setMethodCallHandler(null)
        instanceChannel = null
        networkBlockedStream?.onCancel(null)
        networkBlockedChannel?.setStreamHandler(null)
        networkBlockedStream = null
        networkBlockedChannel = null
        messenger = null
        if (attachedCount == 0) {
            appContext = null
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        attachedActivity = binding.activity
        activityHost = this
        if (instanceChannel != null) {
            primaryChannel = instanceChannel
        }
        shownAt = ++timesShown
        coreListener.choose()

        binding.addActivityResultListener { requestCode, resultCode, _ ->
            if (requestCode == PERM_ONLY_VPN_REQ_CODE) {
                val pending = permissionOnlyConsent.take()
                if (pending != null) {
                    pending.success(finishConsent(permissionOnlyConsentAt, resultCode))
                }
                true
            } else if (requestCode == reqCode.get()) {
                // An asker whose engine is gone would leave a tunnel nobody runs.
                val open = connectConsent.take()?.takeIf { it.asker.messenger != null }
                if (open != null && systemStartIsCurrent(open.tunnel.systemStartAttempt, open.result)) {
                    val answer = finishConsent(connectConsentAt, resultCode)
                    if (answer == ConsentClose.GRANTED) {
                        launchService(open.tunnel, open.result)
                    } else if (answer == ConsentClose.CLOSED_AT_ONCE) {
                        open.result?.error(
                            "CONSENT_CLOSED_AT_ONCE",
                            "VPN consent closed at once",
                            null,
                        )
                    } else {
                        open.result?.error("DENIED", "User denied VPN permission", null)
                    }
                }
                true
            } else false
        }

        binding.addRequestPermissionsResultListener { code, _, grantResults ->
            if (code == NOTIF_REQ_CODE) {
                val tunnel = pendingTunnel
                if (grantResults.isNotEmpty() &&
                    grantResults[0] == android.content.pm.PackageManager.PERMISSION_GRANTED &&
                    tunnel != null
                ) {
                    startVpnService(tunnel, pendingResult)
                } else {
                    pendingResult?.error("NOTIFICATIONS_DENIED", "User denied notifications permission", null)
                    pendingTunnel = null
                    pendingResult = null
                }
                true
            } else if (code == NOTIF_ONLY_REQ_CODE) {
                true
            } else false
        }
    }

    override fun onDetachedFromActivity() {
        leaveActivity()
        dropConsentRequests()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) { onAttachedToActivity(binding) }

    // The recreated activity receives the dialog's result, so the requests stay.
    override fun onDetachedFromActivityForConfigChanges() { leaveActivity() }

    private fun leaveActivity() {
        attachedActivity = null
        if (activityHost === this) activityHost = null
    }

    /** The dialog's result can no longer arrive: whoever asked is told now, and the next request opens a dialog. */
    private fun dropConsentRequests() {
        permissionOnlyConsent.take()?.success(ConsentClose.REFUSED)
        connectConsent.take()?.result?.error("NO_ACTIVITY", "The activity closed before the VPN consent was answered", null)
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "getPlatformVersion" -> result.success("Android ${Build.VERSION.RELEASE}")

            "offerCorePort" -> {
                coreListener.offer(this, (call.arguments as Number).toLong())
                result.success(null)
            }

            // Private, never pruned, and left out of backups: mihomo keeps its
            // cache.db here, state that belongs to this install only.
            "engineHomeDir" -> {
                val ctx = appContext ?: run { result.success(null); return }
                val dir = File(ctx.noBackupFilesDir, "glitch_vpn_core")
                result.success(if (dir.isDirectory || dir.mkdirs()) dir.absolutePath else null)
            }

            "prepareTunnel" -> {
                val texts = NotificationTexts.fromMap(call.argument<Map<String, Any?>>("notification"))
                if (texts == null) {
                    result.error("NO_NOTIFICATION_TEXTS", "prepareTunnel needs the notification texts", null)
                    return
                }
                GlitchVpnService.disconnectAsked = call.argument<Boolean>("disconnectAsked") == true
                val tunnel = TunnelRequest(
                    addresses = call.argument<List<String>>("addresses")?.toTypedArray(),
                    routes = call.argument<List<String>>("routes")?.toTypedArray(),
                    dns = call.argument<List<String>>("dns")?.toTypedArray(),
                    mtu = call.argument<Int>("mtu"),
                    splitType = call.argument<String>("splitType"),
                    splitApps = call.argument<List<String>>("splitApps")?.toTypedArray(),
                    engineEnded = call.argument<Boolean>(GlitchVpnService.EXTRA_ENGINE_ENDED) == true,
                    texts = texts,
                    systemStartAttempt = call.argument<Number>(GlitchVpnService.EXTRA_SYSTEM_START_ATTEMPT)?.toLong(),
                )
                startVpnService(tunnel, result)
            }

            "startProxySession" -> {
                val texts = NotificationTexts.fromMap(call.argument<Map<String, Any?>>("notification"))
                val ctx = appContext
                when {
                    texts == null -> result.error("NO_NOTIFICATION_TEXTS", "startProxySession needs the notification texts", null)
                    ctx == null -> result.error("NO_CONTEXT", "Application context missing", null)
                    else -> {
                        GlitchVpnService.disconnectAsked = call.argument<Boolean>("disconnectAsked") == true
                        val intent = Intent(ctx, GlitchVpnService::class.java).apply {
                            action = GlitchVpnService.ACTION_START_PROXY
                            putExtra(GlitchVpnService.EXTRA_NOTIFICATION_TEXTS, texts.toBundle())
                            call.argument<Number>(GlitchVpnService.EXTRA_SYSTEM_START_ATTEMPT)?.toLong()?.let {
                                putExtra(GlitchVpnService.EXTRA_SYSTEM_START_ATTEMPT, it)
                            }
                        }
                        launchSession(ctx, intent, SessionKind.Proxy, result)
                    }
                }
            }

            "sessionKind" -> result.success(when (GlitchVpnService.sessionKind) {
                SessionKind.Tunnel -> "tunnel"
                SessionKind.Proxy -> "proxy"
                null -> null
            })

            "holdsSession" -> result.success(GlitchVpnService.holds((call.arguments as Number).toLong()))

            "proxyMayReplace" -> result.success(GlitchVpnService.proxyMayReplace)

            "registerSystemStartHandler" -> {
                val ctx = appContext ?: run { result.success(false); return }
                PluginPrefs.setSystemStartHandle(ctx, call.argument<Number>("handle")?.toLong())
                result.success(true)
            }

            "registerDisconnectPressedHandler" -> {
                val ctx = appContext ?: run { result.success(false); return }
                PluginPrefs.setDisconnectPressedHandle(ctx, call.argument<Number>("handle")?.toLong())
                result.success(true)
            }

            "disconnectPressedHandler" -> {
                val ctx = appContext ?: run { result.success(null); return }
                result.success(PluginPrefs.disconnectPressedHandle(ctx))
            }

            // Asked with the session to disconnect, or with none for a start that was cancelled.
            "disconnectPressedSource" -> {
                val session = (call.arguments as? Number)?.toLong()
                val over = GlitchVpnService.hasBegunAnotherThan(session)
                result.success(if (over) "over" else headlessDisconnectSource)
            }

            // The headless entry has returned. That is when its engine is destroyed.
            "headlessDisconnectDone" -> {
                val bound = messenger
                if (bound != null) GlitchVpnService.onHeadlessDisconnectDone(bound)
                result.success(true)
            }

            "setStartWithSystem" -> {
                val ctx = appContext ?: run {
                    result.error("NO_CONTEXT", "Application context missing", null)
                    return
                }
                val enabled = call.argument<Boolean>("enabled") == true
                if (!SystemStartComponents.setEnabled(ctx, enabled)) {
                    result.error("START_WITH_SYSTEM", "Could not set the receivers", null)
                    return
                }
                result.success(true)
            }

            "startWithSystem" -> {
                val ctx = appContext ?: run { result.success(false); return }
                result.success(SystemStartComponents.enabled(ctx))
            }

            "systemStart" -> {
                val ctx = appContext ?: run { result.success(null); return }
                val attempt = (call.arguments as? Number)?.toLong()
                result.success(hashMapOf(
                    "handle" to PluginPrefs.systemStartHandle(ctx),
                    "reason" to attempt?.let(GlitchVpnService::readSystemStartReason),
                ))
            }

            "declineSystemStart" -> {
                val attempt = (call.arguments as? Number)?.toLong()
                if (attempt != null && GlitchVpnService.isSystemStartCurrent(attempt)) {
                    sendServiceAction(GlitchVpnService.ACTION_SYSTEM_START_DECLINED) {
                        putExtra(GlitchVpnService.EXTRA_SYSTEM_START_ATTEMPT, attempt)
                    }
                }
                result.success(true)
            }

            "checkSystemStart" -> {
                if (systemStartIsCurrent((call.arguments as? Number)?.toLong(), result)) result.success(null)
            }

            // disconnect() says so before it waits for a start or a stop under
            // way. One that names a start already over ends nothing.
            "disconnectAsked" -> {
                val attempt = (call.arguments as? Number)?.toLong()
                if (attempt == null || GlitchVpnService.isSystemStartCurrent(attempt)) {
                    GlitchVpnService.disconnectAsked = true
                    appContext?.let(PluginPrefs::forgetSession)
                }
                result.success(null)
            }

            "cancelSystemStart" -> {
                val attempt = (call.arguments as? Number)?.toLong()
                // Dart can still see Idle while Android has a restart queued.
                if (attempt == null) appContext?.let(PluginPrefs::forgetSession)
                result.success(
                    attempt != null && !GlitchVpnService.isSystemStartCurrent(attempt) ||
                        GlitchVpnService.cancelPendingSystemStart(),
                )
            }

            "systemStartDone", "cancelledSystemStartDisconnectDone" -> {
                (call.arguments as? Number)?.toLong()?.let {
                    GlitchVpnService.onCancelledSystemStartDone(it, messenger, call.method != "systemStartDone")
                }
                result.success(null)
            }

            "alwaysOn" -> {
                val state = GlitchVpnService.alwaysOnState()
                result.success(state?.let { hashMapOf("alwaysOn" to it.first, "lockdown" to it.second) })
            }

            "armSessionGuard" -> GlitchVpnService.armSessionGuard(
                swapId = call.argument<String>("swapId") ?: "",
                addresses = call.argument<List<String>>("addresses"),
                routes = call.argument<List<String>>("routes"),
                dns = call.argument<List<String>>("dns")?.toTypedArray(),
                mtu = call.argument<Int>("mtu") ?: GlitchVpnService.DEFAULT_TUN_MTU,
                splitType = call.argument<String>("splitType"),
                splitApps = call.argument<List<String>>("splitApps").orEmpty(),
                awaited = { messenger != null },
                answer = { result.success(it) },
            )

            "dropSessionGuard" -> {
                call.argument<String>("swapId")?.let { GlitchVpnService.dropSessionGuard(it) }
                result.success(null)
            }

            // A service that is not in the foreground holds no session and no
            // notification: starting it only to finalise would be all it did.
            "stopTunnel" -> {
                GlitchVpnService.invalidateSessionGuards(call.endedSession())
                if (GlitchVpnService.inForeground) {
                    sendSessionEnd(GlitchVpnService.ACTION_FINALIZE, call)
                }
                result.success(true)
            }

            "updateNotification" -> {
                pushNotificationUpdate(
                    texts = NotificationTexts.fromMap(call.argument<Map<String, Any?>>("notification")),
                    countryLine = call.argument<String>("countryLine"),
                )
                result.success(true)
            }

            "showNotificationPhase" -> {
                when (val phase = call.argument<String>("phase")) {
                    "connected", "switching", "switched", "switchEnded" -> GlitchVpnService.showConnectionNotification(
                        call.endedSession(),
                        phase,
                        call.argument<Number>("swapRevision")?.toLong(),
                        call.argument<Boolean>("clearCountry") == true,
                    )
                    "replacing" -> GlitchVpnService.beginReplace(call.endedSession())
                    "disconnecting" -> if (GlitchVpnService.sessionKind != null) {
                        GlitchVpnService.invalidateSessionGuards(call.endedSession())
                        sendSessionEnd(GlitchVpnService.ACTION_DISCONNECTING, call)
                    }
                }
                result.success(true)
            }

            "requestNotificationPermission" -> {
                // true = granted/not needed; false = prompt shown (VPN still connects)
                val act = activity
                when {
                    Build.VERSION.SDK_INT < 33 || act == null -> result.success(true)
                    ContextCompat.checkSelfPermission(act, NOTIF_PERMISSION) ==
                        android.content.pm.PackageManager.PERMISSION_GRANTED -> result.success(true)
                    else -> {
                        ActivityCompat.requestPermissions(
                            act, arrayOf(NOTIF_PERMISSION), NOTIF_ONLY_REQ_CODE
                        )
                        result.success(false)
                    }
                }
            }

            "appsListing" -> {
                val offset = call.argument<Int>("offset") ?: 0
                val limit = call.argument<Int>("limit")
                val launchableOnly = call.argument<Boolean>("launchableOnly") ?: true
                val query = call.argument<String>("query")
                bgExecutor.execute {
                    val list = loadInstalledApps(offset, limit, launchableOnly, query)
                    mainHandler.post { result.success(list) }
                }
            }

            "appsInstalled" -> {
                val packages = call.argument<List<Any?>>("packages") ?: emptyList()
                val ctx = appContext ?: run {
                    result.error("NO_CONTEXT", "Application context missing", null)
                    return
                }
                bgExecutor.execute {
                    val installed = try {
                        installedPackagesAmong(PackageManagerIndex(ctx.packageManager), packages)
                    } catch (_: Throwable) {
                        mainHandler.post {
                            result.error("APPS_INSTALLED", "Could not check installed packages", null)
                        }
                        return@execute
                    }
                    mainHandler.post { result.success(installed) }
                }
            }

            "appsLabel" -> {
                val packages = call.argument<List<Any?>>("packages") ?: emptyList()
                bgExecutor.execute {
                    val labels = try {
                        loadAppLabels(packages)
                    } catch (_: Throwable) {
                        emptyMap()
                    }
                    mainHandler.post { result.success(labels) }
                }
            }

            "isAnyVpnActive" -> {
                val ctx = appContext
                if (ctx == null) {
                    result.success(false)
                    return
                }
                val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                if (cm == null) {
                    result.success(false)
                    return
                }
                val activeNetwork = cm.activeNetwork
                if (activeNetwork == null) {
                    result.success(false)
                    return
                }
                val caps = cm.getNetworkCapabilities(activeNetwork)
                val hasVpn = caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
                result.success(hasVpn)
            }

            "appsIcon" -> {
                val packages = call.argument<List<String>>("packages") ?: emptyList()
                bgExecutor.execute {
                    val icons = loadAppIcons(packages)
                    mainHandler.post { result.success(icons) }
                }
            }

            "batteryState" -> {
                val ctx = appContext ?: run { result.success(null); return }
                result.success(readBatteryState(ctx))
            }

            "vpnPermissionGranted" -> {
                val ctx = appContext ?: run { result.success(null); return }
                result.success(readVpnConsent(ctx))
            }

            "requestVpnPermission" -> {
                val ctx = appContext ?: run { result.success(ConsentClose.REFUSED); return }
                val prepare = VpnService.prepare(ctx)
                if (prepare != null) {
                    val host = consentHost
                    val act = host?.attachedActivity ?: run { result.success(ConsentClose.REFUSED); return }
                    val opened = host.permissionOnlyConsent.begin(result, {
                        host.permissionOnlyConsentAt = SystemClock.elapsedRealtime()
                    }) {
                        act.startActivityForResult(prepare, PERM_ONLY_VPN_REQ_CODE)
                    }
                    if (!opened) {
                        result.success(ConsentClose.REFUSED)
                    }
                    return
                }
                result.success(ConsentClose.GRANTED)
            }

            "requestIgnoreBatteryOptimization" -> {
                val ctx = appContext
                val act = activity
                if (ctx == null || act == null) {
                    result.success(false)
                    return
                }
                val pm = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
                if (pm?.isIgnoringBatteryOptimizations(ctx.packageName) == true) {
                    result.success(true) // already exempted
                    return
                }
                try {
                    val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                        data = Uri.parse("package:${ctx.packageName}")
                    }
                    act.startActivity(intent)
                    result.success(true)
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to request battery optimization exemption: ${e.message}")
                    result.success(false)
                }
            }

            else -> result.notImplemented()
        }
    }

    // isIgnoringBatteryOptimizations is API 23. Below that the method must
    // not be called; BatteryLimit answers unrestricted.
    private fun readBatteryState(ctx: Context): String? {
        val sdk = Build.VERSION.SDK_INT
        if (sdk < Build.VERSION_CODES.M) {
            return BatteryLimit.of(sdk, ignoringOptimizations = false, backgroundRestricted = false)
        }
        return try {
            val pm = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
            val ignoring = pm?.isIgnoringBatteryOptimizations(ctx.packageName) == true
            val restricted = sdk >= Build.VERSION_CODES.P &&
                (ctx.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager)
                    ?.isBackgroundRestricted == true
            BatteryLimit.of(sdk, ignoring, restricted)
        } catch (t: Throwable) {
            Log.w(TAG, "battery state: ${t.message}")
            null
        }
    }

    // A read of this app's own op. prepare() would grant it and revoke
    // whichever other app held it, so it is not used here.
    @Suppress("DEPRECATION")
    private fun readVpnConsent(ctx: Context): Boolean? {
        return try {
            val ops = ctx.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ops.unsafeCheckOpNoThrow(VpnConsent.OP, Process.myUid(), ctx.packageName)
            } else {
                ops.checkOpNoThrow(VpnConsent.OP, Process.myUid(), ctx.packageName)
            }
            VpnConsent.granted(mode)
        } catch (t: Throwable) {
            Log.w(TAG, "vpn permission: ${t.message}")
            null
        }
    }

    private fun ensureNotificationPermission(result: Result?): Boolean {
        if (Build.VERSION.SDK_INT < 33) return true
        val ctx = appContext ?: return true

        val granted = (ContextCompat.checkSelfPermission(
            ctx, NOTIF_PERMISSION
        ) == android.content.pm.PackageManager.PERMISSION_GRANTED)

        if (!granted) {
            // Notification permission is requested separately by the Dart layer
            // before connecting. Don't block VPN connection if not granted.
            Log.w(TAG, "Notification permission not granted; VPN will work without notifications")
        }
        return true
    }

    private fun finishConsent(startedAtElapsed: Long, resultCode: Int): String {
        val elapsedMs = SystemClock.elapsedRealtime() - startedAtElapsed
        Log.d(TAG, consentTimingMessage(elapsedMs, resultCode))
        return ConsentClose.classify(resultCode, elapsedMs)
    }

    private fun startVpnService(tunnel: TunnelRequest, result: Result?) {
        val ctx = appContext ?: run {
            result?.error("NO_CONTEXT", "Application context missing", null); return
        }
        if (!systemStartIsCurrent(tunnel.systemStartAttempt, result)) return

        if (!ensureNotificationPermission(result)) {
            pendingTunnel = tunnel
            pendingResult = result
            return
        }

        // prepare() takes the VPN from the app that has it. A running tunnel's
        // switch has no need of it, and nobody asked for it when Android
        // restarts the service. If the VPN is no longer this app's,
        // establish() answers null.
        val switching = GlitchVpnService.replacingTunnel
        val restart = tunnel.systemStartAttempt?.let(GlitchVpnService::isRestart) == true
        if (restart && !switching && isAnyVpnUp(ctx)) {
            result?.error("ANOTHER_VPN_ACTIVE", "Another app's VPN is up", null)
            return
        }
        val prepare = if (restart || switching) null else VpnService.prepare(ctx)
        if (prepare != null) {
            val host = consentHost
            val act = host?.attachedActivity ?: run {
                result?.error("NO_ACTIVITY", "Activity not attached", null); return
            }
            // No dialog opened, or another connect waits for one that is up:
            // the same refusal connect() already reports.
            val opened = host.connectConsent.begin(
                ConnectConsent(this, tunnel, result),
                { host.connectConsentAt = SystemClock.elapsedRealtime() },
            ) {
                act.startActivityForResult(prepare, reqCode.get())
            }
            if (!opened) {
                result?.error("DENIED", "User denied VPN permission", null)
            }
            return
        }

        launchService(tunnel, result)
    }

    // Every network, not the default one: a VPN that excludes this app is never its default.
    @Suppress("DEPRECATION")
    private fun isAnyVpnUp(ctx: Context): Boolean {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        return cm.allNetworks.any {
            cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        }
    }

    private fun launchService(tunnel: TunnelRequest, result: Result?) {
        val ctx = appContext ?: run {
            result?.error("NO_CONTEXT", "Application context missing", null); return
        }

        val svc = Intent(ctx, GlitchVpnService::class.java).apply {
            action = GlitchVpnService.ACTION_START
            if (tunnel.addresses != null) putExtra(GlitchVpnService.EXTRA_ADDRESSES, tunnel.addresses)
            if (tunnel.routes != null) putExtra(GlitchVpnService.EXTRA_ROUTES, tunnel.routes)
            if (!tunnel.dns.isNullOrEmpty()) putExtra(GlitchVpnService.EXTRA_DNS, tunnel.dns)
            if (tunnel.mtu != null) putExtra(GlitchVpnService.EXTRA_MTU, tunnel.mtu)
            if (!tunnel.splitType.isNullOrBlank()) putExtra(GlitchVpnService.EXTRA_SPLIT_TYPE, tunnel.splitType)
            if (tunnel.splitApps != null) putExtra(GlitchVpnService.EXTRA_SPLIT_APPS, tunnel.splitApps)
            putExtra(GlitchVpnService.EXTRA_ENGINE_ENDED, tunnel.engineEnded)
            putExtra(GlitchVpnService.EXTRA_NOTIFICATION_TEXTS, tunnel.texts.toBundle())
            tunnel.systemStartAttempt?.let { putExtra(GlitchVpnService.EXTRA_SYSTEM_START_ATTEMPT, it) }
        }
        launchSession(ctx, svc, SessionKind.Tunnel, result)
    }

    private fun launchSession(ctx: Context, svc: Intent, kind: SessionKind, result: Result?) {
        val attempt = svc.getLongExtra(GlitchVpnService.EXTRA_SYSTEM_START_ATTEMPT, 0L)
        if (!systemStartIsCurrent(attempt.takeIf { it != 0L }, result)) return
        val receiver = object : android.os.ResultReceiver(Handler(Looper.getMainLooper())) {
            override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
                when (resultCode) {
                    GlitchVpnService.RESULT_SESSION_READY -> {
                        val fd = if (kind == SessionKind.Tunnel) {
                            resultData?.getInt(GlitchVpnService.EXTRA_FD, -1)
                        } else {
                            null
                        }
                        opener = this@GlitchVpnCorePlugin.takeIf { messenger != null }
                        if (!kind.startIsReady(fd)) result?.error("NO_FD", "Service returned invalid FD", null)
                        else result?.success(hashMapOf(
                            "fd" to fd,
                            "session" to resultData?.getLong(GlitchVpnService.EXTRA_SESSION),
                        ))
                    }
                    GlitchVpnService.RESULT_SESSION_ERROR -> {
                        val msg = resultData?.getString(GlitchVpnService.EXTRA_ERROR) ?: "Unknown error"
                        val code = resultData?.getString(GlitchVpnService.EXTRA_ERROR_CODE) ?: "TUN_ERROR"
                        result?.error(code, msg, null)
                    }
                }
            }
        }
        svc.putExtra(GlitchVpnService.EXTRA_RESULT_RECEIVER, receiver)

        // A service in the foreground keeps its process there too: a plain
        // start reaches it even from a headless isolate.
        try {
            if (requiresForegroundStart(Build.VERSION.SDK_INT, GlitchVpnService.inForeground)) {
                ContextCompat.startForegroundService(ctx, svc)
            } else {
                ctx.startService(svc)
            }
        } catch (e: RuntimeException) {
            if (!e.foregroundStartNotAllowed()) throw e
            result?.error(FOREGROUND_SERVICE_START_NOT_ALLOWED, "Android refused the foreground service start", null)
        }
    }

    private fun systemStartIsCurrent(attempt: Long?, result: Result?): Boolean {
        if (attempt == null || GlitchVpnService.isSystemStartCurrent(attempt)) return true
        result?.error(SYSTEM_START_CANCELLED, "Android system start was cancelled", null)
        return false
    }

    private fun sendServiceAction(action: String, extras: Intent.() -> Unit = {}) {
        val ctx = appContext ?: return
        ctx.startService(Intent(ctx, GlitchVpnService::class.java).apply {
            this.action = action
            extras()
        })
    }

    // An isolate that did not start the session names none: it means the one
    // held now. So does the interface, or a system start's handler, that hears
    // the core and still names its own after another has opened a session.
    private fun MethodCall.endedSession(): Long? {
        val named = argument<Number>("session")?.toLong()
        val hearsAnothers = coreListener.hears(this@GlitchVpnCorePlugin) &&
            opener !== this@GlitchVpnCorePlugin && claim != HANDLER_CLAIM
        return named.takeUnless { hearsAnothers } ?: GlitchVpnService.currentSession
    }

    private fun sendSessionEnd(action: String, call: MethodCall) = sendServiceAction(action) {
        call.endedSession()?.let { putExtra(GlitchVpnService.EXTRA_SESSION, it) }
    }

    private fun pushNotificationUpdate(
        texts: NotificationTexts?,
        countryLine: String?,
    ) {
        val ctx = appContext ?: return
        if (GlitchVpnService.sessionKind == null) return
        val i = Intent(ctx, GlitchVpnService::class.java).apply {
            action = GlitchVpnService.ACTION_UPDATE
            if (texts != null) putExtra(GlitchVpnService.EXTRA_NOTIFICATION_TEXTS, texts.toBundle())
            if (countryLine != null) putExtra(GlitchVpnService.EXTRA_COUNTRY_LINE, countryLine)
        }
        ctx.startService(i)
    }
}

private class ConnectConsent(
    val asker: GlitchVpnCorePlugin,
    val tunnel: TunnelRequest,
    val result: Result?,
)

private class TunnelRequest(
    val addresses: Array<String>?,
    val routes: Array<String>?,
    val dns: Array<String>?,
    val mtu: Int?,
    val splitType: String?,
    val splitApps: Array<String>?,
    val engineEnded: Boolean,
    val texts: NotificationTexts,
    val systemStartAttempt: Long?,
)
