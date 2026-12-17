package com.example.glitch_vpn_core_example

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import com.glitch_vpn.core.GlitchVpnService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Shows what native code of an app sees of the session: the phase, read from
 * [GlitchVpnService.phase] and announced by its broadcast. A tile or a shortcut
 * reads it the same way, with no Dart running.
 */
class MainActivity : FlutterActivity() {
    private var receiver: BroadcastReceiver? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "example/session_phase")
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "phase" -> result.success(GlitchVpnService.phase.name)
                "quickStart" -> {
                    quickStart()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        val phaseReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                channel.invokeMethod("phaseChanged", GlitchVpnService.phase.name)
            }
        }
        val phaseChanges = IntentFilter(GlitchVpnService.ACTION_SESSION_PHASE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(phaseReceiver, phaseChanges, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(phaseReceiver, phaseChanges)
        }
        receiver = phaseReceiver
    }

    private fun quickStart() {
        val start = Intent(this, GlitchVpnService::class.java).setAction(GlitchVpnService.ACTION_QUICK_START)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(start) else startService(start)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        receiver?.let(::unregisterReceiver)
        receiver = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
