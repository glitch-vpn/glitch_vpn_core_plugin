package com.glitch_vpn.core

import android.app.Activity
import kotlin.test.Test
import kotlin.test.assertEquals

internal class ConsentFocusTest {
    @Test
    fun theTimingLogNamesTheElapsedTimeAndTheResult() {
        assertEquals(
            "consent elapsedMs=99 resultCode=${Activity.RESULT_CANCELED}",
            consentTimingMessage(99, Activity.RESULT_CANCELED),
        )
        assertEquals(
            "consent elapsedMs=720 resultCode=${Activity.RESULT_OK}",
            consentTimingMessage(720, Activity.RESULT_OK),
        )
    }
}
