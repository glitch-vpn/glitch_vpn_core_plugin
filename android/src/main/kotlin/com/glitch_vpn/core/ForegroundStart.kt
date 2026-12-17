package com.glitch_vpn.core

import android.app.ForegroundServiceStartNotAllowedException
import android.os.Build

internal const val FOREGROUND_SERVICE_START_NOT_ALLOWED = "FOREGROUND_SERVICE_START_NOT_ALLOWED"

internal fun requiresForegroundStart(sdk: Int, inForeground: Boolean) =
    sdk >= Build.VERSION_CODES.O && !inForeground

internal fun RuntimeException.foregroundStartNotAllowed(sdk: Int = Build.VERSION.SDK_INT): Boolean =
    sdk >= Build.VERSION_CODES.S && this is ForegroundServiceStartNotAllowedException
