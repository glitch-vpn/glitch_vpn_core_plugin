package com.glitch_vpn.core

import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import org.mockito.Mockito

internal class InstalledAppsListingTest {
    private val own = "app.example.own"

    @Test
    fun aPackageNameQueryWithoutALimitMatchesEveryPackageContainingIt() {
        val labeled = mutableListOf<String>()
        val index = FakeIndex(
            listOf(
                app("com.android.chrome", "Chrome", labeled),
                app("com.android.chrome.beta", "Chrome Beta", labeled),
                app("com.google.android.apps.maps", "Maps", labeled),
            ),
        )

        val page = installedAppsPage(index, own, 0, null, false, "  com.android.chrome  ")

        assertEquals(
            listOf(
                mapOf("package" to "com.android.chrome", "name" to "Chrome"),
                mapOf("package" to "com.android.chrome.beta", "name" to "Chrome Beta"),
            ),
            page["items"],
        )
        assertEquals(2, page["total"])
        assertEquals(emptyList(), index.lookups)
    }

    @Test
    fun aNameQueryMatchesTheLabelCaselessly() {
        val labeled = mutableListOf<String>()
        val maps = app("com.google.android.apps.nav", "Maps", labeled)
        val index = FakeIndex(listOf(app("com.android.chrome", "Chrome", labeled), maps))

        val page = installedAppsPage(index, own, 0, null, false, "MAPS")

        assertEquals(
            mapOf(
                "items" to listOf(mapOf("package" to maps.packageName, "name" to "Maps")),
                "total" to 1,
            ),
            page,
        )
    }

    @Test
    fun aListingWithoutAQueryLabelsOnlyThePage() {
        val labeled = mutableListOf<String>()
        val index = FakeIndex(
            listOf(
                app("com.android.chrome", "Chrome", labeled),
                app("com.android.chrome.beta", "Chrome Beta", labeled),
                app("com.google.android.apps.maps", "Maps", labeled),
            ),
        )

        val page = installedAppsPage(index, own, 0, 1, false, null)

        assertEquals(
            listOf(mapOf("package" to "com.android.chrome", "name" to "Chrome")),
            page["items"],
        )
        assertEquals(3, page["total"])
        assertEquals(listOf("com.android.chrome"), labeled)
    }

    @Test
    fun theInstalledPackagesAreFoundWithoutLabelsOrTheListing() {
        val labeled = mutableListOf<String>()
        val index = FakeIndex(
            listOf(
                app("com.android.chrome", "Chrome", labeled, system = true),
                app("com.google.android.apps.maps", "Maps", labeled),
            ),
        )

        val installed = installedPackagesAmong(
            index,
            listOf(
                "com.google.android.apps.maps",
                "com.missing.app",
                "chrome",
                7,
                null,
                "com.android.chrome",
                "com.android.chrome",
            ),
        )

        assertEquals(listOf("com.google.android.apps.maps", "com.android.chrome"), installed)
        assertEquals(emptyList(), labeled)
        assertEquals(
            listOf("com.google.android.apps.maps", "com.missing.app", "com.android.chrome"),
            index.lookups,
        )
    }

    @Test
    fun aMissingPackageCanLeaveTheInstalledSetEmpty() {
        val manager = Mockito.mock(PackageManager::class.java)
        val missing = "com.example.missing"
        Mockito.`when`(manager.getApplicationInfo(missing, 0))
            .thenThrow(PackageManager.NameNotFoundException())

        assertEquals(emptyList(), installedPackagesAmong(PackageManagerIndex(manager), listOf(missing)))
    }

    @Test
    fun oneFailedLookupFailsTheQueryButLeavesOtherLabelsAvailable() {
        val manager = Mockito.mock(PackageManager::class.java)
        val info = ApplicationInfo().apply { packageName = "com.example.app" }
        Mockito.`when`(manager.getApplicationInfo(info.packageName, 0)).thenReturn(info)
        Mockito.`when`(manager.getApplicationLabel(info)).thenReturn("Example")
        Mockito.`when`(manager.getApplicationInfo("com.example.other", 0)).thenThrow(SecurityException())
        val index = PackageManagerIndex(manager)
        val names = listOf(info.packageName, "com.example.other")

        assertFailsWith<SecurityException> { installedPackagesAmong(index, names) }
        assertEquals(mapOf(info.packageName to "Example"), installedAppLabels(index, own, names.reversed()))
    }

    @Test
    fun labelsNameOnlyThePackagesAskedFor() {
        val labeled = mutableListOf<String>()
        val index = FakeIndex(
            listOf(
                app("com.android.chrome", "Chrome", labeled, system = true),
                app("com.android.chrome.beta", "Chrome Beta", labeled),
                app("com.google.android.apps.maps", "Maps", labeled, enabled = false),
            ),
        )

        val labels = installedAppLabels(
            index,
            own,
            listOf("com.google.android.apps.maps", "com.android.chrome", "com.android.chrome"),
        )

        assertEquals(
            mapOf("com.google.android.apps.maps" to "Maps", "com.android.chrome" to "Chrome"),
            labels,
        )
        assertEquals(listOf("com.google.android.apps.maps", "com.android.chrome"), labeled)
        assertEquals(
            listOf("com.google.android.apps.maps", "com.android.chrome"),
            index.lookups,
        )
    }

    @Test
    fun labelsLeaveOutWhatIsNotListed() {
        val labeled = mutableListOf<String>()
        val index = FakeIndex(listOf(app(own, "Glitch", labeled), app("com.android.chrome", "Chrome", labeled)))

        val labels = installedAppLabels(
            index,
            own,
            listOf(own, "com.missing.app", "chrome", 7, null, "com.android.chrome"),
        )

        assertEquals(mapOf("com.android.chrome" to "Chrome"), labels)
        assertEquals(listOf("com.android.chrome"), labeled)
        assertEquals(listOf(own, "com.missing.app", "com.android.chrome"), index.lookups)
    }

    @Test
    fun noPackagesAskedForReadsNothing() {
        val index = FakeIndex(emptyList())

        assertEquals(emptyMap(), installedAppLabels(index, own, emptyList()))
        assertEquals(emptyList(), index.lookups)
    }
}

internal class FakeIndex(
    private val apps: List<InstalledApp>,
    private val launchers: Set<String> = emptySet(),
) : InstalledAppIndex {
    val lookups = mutableListOf<String>()

    override fun launchablePackages(): Set<String> = launchers

    override fun installedApplications(): List<InstalledApp> = apps

    override fun application(packageName: String): InstalledApp? {
        lookups += packageName
        return apps.firstOrNull { it.packageName == packageName }
    }
}

internal fun app(
    packageName: String,
    label: String,
    labeled: MutableList<String>,
    system: Boolean = false,
    enabled: Boolean = true,
) = InstalledApp(packageName, system, enabled) {
    labeled.add(packageName)
    label
}
