package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

internal class SessionStopTest {
    @Test
    fun aRevokePinnedBeforeTheNextTunnelDoesNotStopIt() {
        val sessions = SessionGeneration()
        val stops = SessionStop(sessions)
        val revoked = sessions.begin()
        val pinned = sessions.current
        assertEquals(revoked, pinned)
        sessions.begin()
        assertNull(stops.claim(pinned, DisconnectSource.REVOKED))
        assertNull(stops.claim(pinned, DisconnectSource.TAKEN_OVER))
    }

    @Test
    fun aRevokeOfTheSessionStillCurrentIsReported() {
        val sessions = SessionGeneration()
        val stops = SessionStop(sessions)
        val session = sessions.begin()
        assertEquals(session, sessions.current)
        assertEquals(DisconnectSource.REVOKED, stops.claim(session, DisconnectSource.REVOKED))
    }

    @Test
    fun theFirstSourceOfASessionIsTheOnlyCall() {
        val sessions = SessionGeneration()
        val stops = SessionStop(sessions)
        val session = sessions.begin()
        assertEquals(
            DisconnectSource.NOTIFICATION,
            stops.claim(session, DisconnectSource.NOTIFICATION),
        )
        assertNull(stops.claim(session, DisconnectSource.REVOKED))
        assertNull(stops.claim(session, DisconnectSource.TAKEN_OVER))
    }

    @Test
    fun aRevokeStandsWhenDisconnectFollows() {
        val sessions = SessionGeneration()
        val stops = SessionStop(sessions)
        val session = sessions.begin()
        assertEquals(
            DisconnectSource.TAKEN_OVER,
            stops.claim(session, DisconnectSource.TAKEN_OVER),
        )
        assertNull(stops.claim(session, DisconnectSource.NOTIFICATION))
    }

    @Test
    fun aSessionThatHasEndedIsNotStopped() {
        val sessions = SessionGeneration()
        val stops = SessionStop(sessions)
        val session = sessions.begin()
        sessions.end()
        assertNull(stops.claim(session, DisconnectSource.NOTIFICATION))
    }

    @Test
    fun theNextSessionIsStoppedOnItsOwnFirstSource() {
        val sessions = SessionGeneration()
        val stops = SessionStop(sessions)
        val first = sessions.begin()
        assertEquals(DisconnectSource.REVOKED, stops.claim(first, DisconnectSource.REVOKED))
        sessions.end()
        val second = sessions.begin()
        assertEquals(
            DisconnectSource.NOTIFICATION,
            stops.claim(second, DisconnectSource.NOTIFICATION),
        )
        assertNull(stops.claim(second, DisconnectSource.REVOKED))
    }
}
