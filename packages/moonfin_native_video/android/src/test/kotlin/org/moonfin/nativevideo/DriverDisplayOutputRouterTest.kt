package org.moonfin.nativevideo

import android.graphics.SurfaceTexture
import android.view.Surface
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28], manifest = Config.NONE)
class DriverDisplayOutputRouterTest {
    private data class Launch(val candidate: DriverDisplayCandidate, val generation: Long, val token: String)
    private data class Attachment(val surface: Surface, val generation: Long, val width: Int, val height: Int)

    private class Sink : DriverDisplaySink {
        var live = true
        var accept = true
        val attachments = mutableListOf<Attachment>()
        val restores = mutableListOf<Long>()
        override val isLive: Boolean get() = live
        override fun attach(surface: Surface, generation: Long, width: Int, height: Int): Boolean {
            attachments.add(Attachment(surface, generation, width, height))
            return accept
        }
        override fun restoreCenter(generation: Long) { restores.add(generation) }
    }

    private class Fixture {
        var product = "aegean_orange"
        var displays = listOf(DriverDisplayCandidate(7, 2000, 810))
        var allowed = true
        var launchSucceeds = true
        var launchThrows = false
        var nextToken = 0
        val publicChecks = mutableListOf<Int>()
        val launches = mutableListOf<Launch>()
        val closes = mutableListOf<Pair<Long, String>>()
        val events = mutableListOf<DriverDisplayState>()
        val validSurfaces = java.util.IdentityHashMap<Surface, Boolean>()
        val router = DriverDisplayOutputRouter(
            inventory = { DriverDisplayInventory.qualify(product, displays) },
            launchAllowed = { id -> publicChecks.add(id); allowed },
            launch = { candidate, generation, token ->
                launches.add(Launch(candidate, generation, token))
                if (launchThrows) throw IllegalStateException("launch failed")
                launchSucceeds
            },
            close = { generation, token -> closes.add(generation to token) },
            publish = { state -> events.add(state) },
            tokenFactory = { "token-${++nextToken}" },
            surfaceValid = { surface -> validSurfaces[surface] == true },
        )

        fun sink(kind: DriverDisplayBackend = DriverDisplayBackend.MEDIA3) = Sink().also { router.registerSink(kind, it) }
        fun surface(id: Int = 1): Surface = Surface(SurfaceTexture(id)).also { validSurfaces[it] = true }
        fun switch(kind: DriverDisplayBackend = DriverDisplayBackend.MEDIA3): Launch {
            router.switch(DriverDisplayTarget.DRIVER, kind)
            return launches.last()
        }
        fun ready(launch: Launch, surface: Surface = surface(), width: Int = 2000, height: Int = 810) =
            router.surfaceReady(launch.token, launch.generation, launch.candidate.displayId, surface, width, height)
    }

    @Test
    fun `center is the default and probe never launches an activity`() {
        val f = Fixture()
        val initial = f.router.state
        assertEquals(DriverDisplayTarget.CENTER, initial.target)
        assertFalse(initial.available)
        assertEquals(0L, initial.generation)
        assertFalse(initial.switching)
        assertEquals(emptyList<Launch>(), f.launches)

        val result = f.router.probe()
        assertEquals(DriverDisplayTarget.CENTER, result.target)
        assertTrue(result.available)
        assertFalse(result.switching)
        assertEquals(0L, result.generation)
        assertEquals(listOf(7), f.publicChecks)
        assertEquals(emptyList<Launch>(), f.launches)
        assertEquals(listOf(result), f.events)
        assertEquals(mapOf("target" to "center", "available" to true, "generation" to 0L,
            "reason" to "center", "displayId" to 7, "width" to 2000, "height" to 810), result.toEvent())

        f.router.probe()
        assertEquals(listOf(result), f.events)
        assertEquals(emptyList<Launch>(), f.launches)
    }

    @Test
    fun `native wire names are exact and invalid backend names never fall back`() {
        assertEquals("center", DriverDisplayTarget.CENTER.wire)
        assertEquals("driver", DriverDisplayTarget.DRIVER.wire)
        assertEquals("media3", DriverDisplayBackend.MEDIA3.wire)
        assertEquals("mpv", DriverDisplayBackend.MPV.wire)
        assertEquals(DriverDisplayTarget.CENTER, DriverDisplayTarget.fromWire("center"))
        assertEquals(DriverDisplayTarget.DRIVER, DriverDisplayTarget.fromWire("driver"))
        assertEquals(DriverDisplayBackend.MEDIA3, DriverDisplayBackend.fromWire("media3"))
        assertEquals(DriverDisplayBackend.MPV, DriverDisplayBackend.fromWire("mpv"))
        assertNull(DriverDisplayTarget.fromWire("passenger"))
        assertNull(DriverDisplayBackend.fromWire("other"))
        assertNull(DriverDisplayBackend.fromWire("MPV"))
    }

    @Test
    fun `unavailable probe emits no fabricated display or geometry and never launches`() {
        val f = Fixture().apply { product = "other" }
        val result = f.router.probe()
        assertEquals(DriverDisplayTarget.CENTER, result.target)
        assertFalse(result.available)
        assertEquals("unsupported_product", result.reason)
        assertEquals(mapOf("target" to "center", "available" to false, "generation" to 0L,
            "reason" to "unsupported_product"), result.toEvent())
        assertEquals(emptyList<Int>(), f.publicChecks)
        assertEquals(emptyList<Launch>(), f.launches)
    }

    @Test
    fun `switching to a qualified driver launches only for an explicit request`() {
        val f = Fixture()
        val sink = f.sink()
        f.router.probe()
        assertTrue(f.launches.isEmpty())

        val switching = f.router.switch(DriverDisplayTarget.DRIVER, DriverDisplayBackend.MEDIA3)
        val launch = f.launches.single()
        assertEquals(DriverDisplayTarget.DRIVER, switching.target)
        assertTrue(switching.available)
        assertTrue(switching.switching)
        assertEquals("switching", switching.reason)
        assertTrue(switching.generation > 0)
        assertEquals(switching.generation, launch.generation)
        assertTrue(launch.token.isNotBlank())
        assertEquals(7, launch.candidate.displayId)
        assertEquals(listOf(7, 7), f.publicChecks)
        assertTrue(sink.attachments.isEmpty())
        assertEquals(mapOf("target" to "driver", "available" to true, "generation" to launch.generation,
            "reason" to "switching", "displayId" to 7, "width" to 2000, "height" to 810), switching.toEvent())

        f.router.probe()
        assertEquals(1, f.launches.size)
    }

    @Test
    fun `a second switch to the pending driver does not launch again`() {
        val f = Fixture()
        f.sink()
        val first = f.switch()
        val second = f.router.switch(DriverDisplayTarget.DRIVER, DriverDisplayBackend.MEDIA3)
        assertEquals(listOf(first), f.launches)
        assertEquals(first.generation, second.generation)
        assertTrue(second.switching)
    }

    @Test
    fun `a live exact surface is attached once to the requested backend`() {
        val f = Fixture()
        val media3 = f.sink()
        val mpv = f.sink(DriverDisplayBackend.MPV)
        val launch = f.switch(DriverDisplayBackend.MPV)
        val surface = f.surface()
        assertTrue(f.ready(launch, surface))
        assertEquals(listOf(Attachment(surface, launch.generation, 2000, 810)), mpv.attachments)
        assertTrue(media3.attachments.isEmpty())
        assertEquals(DriverDisplayTarget.DRIVER, f.router.state.target)
        assertEquals("ready", f.router.state.reason)
        assertFalse(f.router.state.switching)
        assertEquals(launch.generation, f.router.state.generation)
        assertEquals("ready", f.events.last().toEvent()["reason"])

        assertFalse(f.ready(launch, surface))
        assertEquals(1, mpv.attachments.size)
    }

    @Test
    fun `a stale generation and a forged token never steal a newer surface`() {
        val f = Fixture()
        val sink = f.sink()
        val old = f.switch()
        f.router.restoreCenter()
        val current = f.switch()
        assertTrue(current.generation > old.generation)
        assertNotEquals(old.token, current.token)

        assertFalse(f.ready(old))
        assertFalse(f.router.surfaceReady("forged", current.generation, 7, f.surface(2), 2000, 810))
        assertFalse(f.router.surfaceReady(current.token, current.generation + 1, 7, f.surface(3), 2000, 810))
        assertTrue(f.router.state.switching)
        assertTrue(sink.attachments.isEmpty())
        val latest = f.surface(4)
        assertTrue(f.ready(current, latest))
        assertEquals(listOf(Attachment(latest, current.generation, 2000, 810)), sink.attachments)
        assertFalse(f.ready(old))
        assertEquals(1, sink.attachments.size)
    }

    @Test
    fun `wrong physical display and geometry are not admitted by a valid token`() {
        val f = Fixture()
        val sink = f.sink()
        val launch = f.switch()
        val surface = f.surface()
        assertFalse(f.router.surfaceReady(launch.token, launch.generation, 2, surface, 2000, 810))
        assertFalse(f.ready(launch, surface, width = 1920, height = 1080))
        assertFalse(f.ready(launch, surface, width = 810, height = 2000))
        assertFalse(f.ready(launch, surface, width = 0))
        assertTrue(sink.attachments.isEmpty())
        assertTrue(f.router.state.switching)
        assertTrue(f.ready(launch, surface))
    }

    @Test
    fun `a surface that is not live does not consume the admission token`() {
        val f = Fixture()
        val sink = f.sink()
        val launch = f.switch()
        val dead = f.surface()
        f.validSurfaces[dead] = false
        assertFalse(f.ready(launch, dead))
        assertTrue(sink.attachments.isEmpty())
        assertTrue(f.router.state.switching)
        val live = f.surface(2)
        assertTrue(f.ready(launch, live))
        assertEquals(listOf(Attachment(live, launch.generation, 2000, 810)), sink.attachments)
    }

    @Test
    fun `a different surface cannot replay the Activity token even when it is live`() {
        val f = Fixture()
        val sink = f.sink()
        val launch = f.switch()
        val original = f.surface(1)
        val replacement = f.surface(2)
        assertTrue(f.ready(launch, original))
        assertFalse(f.ready(launch, replacement))
        assertEquals(listOf(Attachment(original, launch.generation, 2000, 810)), sink.attachments)
        assertTrue(f.router.surfaceDestroyed(launch.token, launch.generation, 7, original))
        assertEquals(DriverDisplayTarget.CENTER, f.router.state.target)
        assertTrue(sink.restores.isNotEmpty())
        assertFalse(f.ready(launch, replacement))
    }

    @Test
    fun `a destroyed surface restores center and stale destruction cannot clear a successor`() {
        val f = Fixture()
        val sink = f.sink()
        val first = f.switch()
        val old = f.surface(1)
        assertTrue(f.ready(first, old))
        assertTrue(f.router.surfaceDestroyed(first.token, first.generation, 7, old))
        assertEquals(DriverDisplayTarget.CENTER, f.router.state.target)
        assertEquals("surface_lost", f.router.state.reason)
        assertEquals(listOf(f.router.state.generation), sink.restores)
        assertTrue(f.router.state.generation > first.generation)
        assertEquals(listOf(first.generation to first.token), f.closes)
        assertFalse(f.router.surfaceDestroyed(first.token, first.generation, 7, old))

        val second = f.switch()
        val current = f.surface(2)
        assertTrue(f.ready(second, current))
        assertFalse(f.router.surfaceDestroyed(first.token, first.generation, 7, old))
        assertFalse(f.router.surfaceDestroyed(second.token, second.generation, 7, old))
        assertFalse(f.router.surfaceDestroyed("forged", second.generation, 7, current))
        assertEquals(DriverDisplayTarget.DRIVER, f.router.state.target)
        assertEquals("ready", f.router.state.reason)
        assertEquals(1, sink.restores.size)
    }

    @Test
    fun `explicit restore fences pending callbacks and is idempotent`() {
        val f = Fixture()
        val sink = f.sink()
        val launch = f.switch()
        val restored = f.router.restoreCenter()
        assertEquals(DriverDisplayTarget.CENTER, restored.target)
        assertEquals("center", restored.reason)
        assertTrue(restored.generation > launch.generation)
        assertEquals(listOf(restored.generation), sink.restores)
        assertEquals(listOf(launch.generation to launch.token), f.closes)
        assertFalse(f.ready(launch))
        assertFalse(f.router.surfaceDestroyed(launch.token, launch.generation, 7, f.surface(2)))
        assertEquals(restored, f.router.restoreCenter())
        assertEquals(listOf(restored.generation), sink.restores)
        assertEquals(1, f.closes.size)
    }

    @Test
    fun `switch back uses the same restore path and fences an active surface`() {
        val f = Fixture()
        val sink = f.sink()
        val launch = f.switch()
        val surface = f.surface()
        assertTrue(f.ready(launch, surface))
        val center = f.router.switch(DriverDisplayTarget.CENTER, DriverDisplayBackend.MEDIA3)
        assertEquals(DriverDisplayTarget.CENTER, center.target)
        assertEquals("center", center.reason)
        assertTrue(center.generation > launch.generation)
        assertEquals(listOf(center.generation), sink.restores)
        assertFalse(f.router.surfaceDestroyed(launch.token, launch.generation, 7, surface))
        assertEquals(listOf(launch.generation to launch.token), f.closes)
    }

    @Test
    fun `a public launch denial never starts an activity or silently substitutes a different panel`() {
        val f = Fixture().apply { allowed = false }
        val sink = f.sink()
        val result = f.router.switch(DriverDisplayTarget.DRIVER, DriverDisplayBackend.MEDIA3)
        assertEquals(DriverDisplayTarget.CENTER, result.target)
        assertFalse(result.available)
        assertEquals("launch_denied", result.reason)
        assertEquals(listOf(7), f.publicChecks)
        assertTrue(f.launches.isEmpty())
        assertTrue(sink.attachments.isEmpty())
    }

    @Test
    fun `an unavailable or ambiguous target never launches or falls back to another panel`() {
        val cases = listOf(
            "other" to listOf(DriverDisplayCandidate(7, 2000, 810)),
            "aegean_orange" to emptyList(),
            "aegean_orange" to listOf(DriverDisplayCandidate(7, 2000, 810), DriverDisplayCandidate(9, 2000, 810)),
            "aegean_orange" to listOf(DriverDisplayCandidate(7, 2000, 810, on = false)),
            "aegean_orange" to listOf(DriverDisplayCandidate(7, 2000, 810, privateDisplay = true)),
            "aegean_orange" to listOf(DriverDisplayCandidate(7, 1920, 1080)),
        )
        for ((product, displays) in cases) {
            val f = Fixture().apply { this.product = product; this.displays = displays }
            val sink = f.sink()
            val result = f.router.switch(DriverDisplayTarget.DRIVER, DriverDisplayBackend.MEDIA3)
            assertEquals(DriverDisplayTarget.CENTER, result.target)
            assertFalse(result.available)
            assertTrue(f.launches.isEmpty())
            assertTrue(f.publicChecks.isEmpty())
            assertTrue(sink.attachments.isEmpty())
        }
    }

    @Test
    fun `an explicit center request with no driver work never launches`() {
        val f = Fixture()
        val sink = f.sink()
        val result = f.router.switch(DriverDisplayTarget.CENTER, DriverDisplayBackend.MEDIA3)
        assertEquals(DriverDisplayTarget.CENTER, result.target)
        assertEquals(0L, result.generation)
        assertTrue(f.launches.isEmpty())
        assertTrue(sink.restores.isEmpty())
    }

    @Test
    fun `public permission revoked between launch and readiness restores center`() {
        val f = Fixture()
        val sink = f.sink()
        val launch = f.switch()
        f.allowed = false
        assertFalse(f.ready(launch))
        assertEquals(DriverDisplayTarget.CENTER, f.router.state.target)
        assertFalse(f.router.state.available)
        assertEquals("launch_denied", f.router.state.reason)
        assertTrue(sink.attachments.isEmpty())
        assertEquals(listOf(f.router.state.generation), sink.restores)
        assertEquals(listOf(launch.generation to launch.token), f.closes)
    }

    @Test
    fun `an actual launch failure restores center and fences its token`() {
        for (throws in listOf(false, true)) {
            val f = Fixture().apply { launchSucceeds = false; launchThrows = throws }
            val sink = f.sink()
            val result = f.router.switch(DriverDisplayTarget.DRIVER, DriverDisplayBackend.MEDIA3)
            assertEquals(DriverDisplayTarget.CENTER, result.target)
            assertEquals("launch_failed", result.reason)
            assertEquals(1, f.launches.size)
            val launch = f.launches.single()
            assertFalse(f.ready(launch))
            assertTrue(sink.attachments.isEmpty())
        }
    }

    @Test
    fun `an unavailable backend never borrows another registered sink`() {
        val f = Fixture()
        val media3 = f.sink()
        val result = f.router.switch(DriverDisplayTarget.DRIVER, DriverDisplayBackend.MPV)
        assertEquals(DriverDisplayTarget.CENTER, result.target)
        assertEquals("sink_unavailable", result.reason)
        assertTrue(f.launches.isEmpty())
        assertTrue(media3.attachments.isEmpty())

        val mpv = f.sink(DriverDisplayBackend.MPV)
        mpv.live = false
        assertEquals("sink_unavailable", f.router.switch(DriverDisplayTarget.DRIVER, DriverDisplayBackend.MPV).reason)
        assertTrue(f.launches.isEmpty())
        assertTrue(media3.attachments.isEmpty())
    }

    @Test
    fun `a sink that dies before readiness cannot attach a live surface`() {
        val f = Fixture()
        val sink = f.sink()
        val launch = f.switch()
        sink.live = false
        assertFalse(f.ready(launch))
        assertTrue(sink.attachments.isEmpty())
        assertEquals(DriverDisplayTarget.CENTER, f.router.state.target)
        assertEquals("sink_unavailable", f.router.state.reason)
        assertEquals(listOf(launch.generation to launch.token), f.closes)
    }

    @Test
    fun `an explicit sink attach refusal restores center and does not replay the token`() {
        val f = Fixture()
        val sink = f.sink().apply { accept = false }
        val launch = f.switch()
        val surface = f.surface()
        assertFalse(f.ready(launch, surface))
        assertEquals(listOf(Attachment(surface, launch.generation, 2000, 810)), sink.attachments)
        assertEquals(DriverDisplayTarget.CENTER, f.router.state.target)
        assertEquals("attach_failed", f.router.state.reason)
        assertEquals(listOf(f.router.state.generation), sink.restores)
        assertEquals(listOf(launch.generation to launch.token), f.closes)
        sink.accept = true
        assertFalse(f.ready(launch, surface))
        assertEquals(1, sink.attachments.size)
    }

    @Test
    fun `inventory loss or ambiguity revokes the active output without retargeting`() {
        for (replacement in listOf(
            emptyList(),
            listOf(DriverDisplayCandidate(7, 2000, 810, on = false)),
            listOf(DriverDisplayCandidate(7, 2000, 810), DriverDisplayCandidate(9, 2000, 810)),
            listOf(DriverDisplayCandidate(9, 2000, 810)),
        )) {
            val f = Fixture()
            val sink = f.sink()
            val launch = f.switch()
            val surface = f.surface()
            assertTrue(f.ready(launch, surface))
            f.displays = replacement
            val probe = f.router.probe()
            assertEquals(DriverDisplayTarget.CENTER, probe.target)
            assertEquals(1, f.launches.size)
            assertEquals(listOf(probe.generation), sink.restores)
            assertFalse(f.ready(launch, surface))
            assertEquals(listOf(launch.generation to launch.token), f.closes)
            if (replacement.size == 1 && replacement.single().displayId == 9) {
                assertTrue(probe.available)
                assertEquals("target_changed", probe.reason)
                assertEquals(9, probe.displayId)
            } else {
                assertFalse(probe.available)
                assertNull(probe.displayId)
            }
        }
    }

    @Test
    fun `same target inventory refresh preserves its surface and generation`() {
        val f = Fixture()
        val sink = f.sink()
        val launch = f.switch()
        val surface = f.surface()
        assertTrue(f.ready(launch, surface))
        f.displays = listOf(DriverDisplayCandidate(7, 2000, 810), DriverDisplayCandidate(2, 1920, 1080))
        val result = f.router.probe()
        assertEquals(DriverDisplayTarget.DRIVER, result.target)
        assertEquals("ready", result.reason)
        assertEquals(launch.generation, result.generation)
        assertTrue(sink.restores.isEmpty())
        assertEquals(1, f.launches.size)
        assertEquals(1, sink.attachments.size)
    }

    @Test
    fun `the native channel exposes the frozen method and state event names`() {
        val plugin = sourceFile("NativeVideoPlugin.kt")
        val router = sourceIfExists("DriverDisplayOutputRouter.kt").orEmpty()
        val source = plugin + "\n" + router
        for (name in listOf("moonfin/driver_display", "probe", "switch", "restoreCenter", "stateChanged")) {
            assertTrue(name, source.contains("\"$name\""))
        }
    }

    @Test
    fun `the Activity declares the nonfocusable nontouchable flags and token admission boundary`() {
        val source = sourceFile("DriverDisplayActivity.kt")
        val router = sourceIfExists("DriverDisplayOutputRouter.kt").orEmpty()
        assertTrue(Regex("FLAG_NOT_FOCUSABLE").containsMatchIn(source))
        assertTrue(Regex("FLAG_NOT_TOUCHABLE").containsMatchIn(source))
        assertTrue(Regex("(?:setFlags|addFlags)\\s*\\(").containsMatchIn(source))
        assertTrue(Regex("\\.surfaceReady\\s*\\(").containsMatchIn(source))
        assertTrue(Regex("\\.surfaceDestroyed\\s*\\(").containsMatchIn(source))
        assertTrue(Regex("\\bisValid\\b").containsMatchIn(source + "\n" + router))
    }

    @Test
    fun `activity loss without a surface only retires its exact pending token`() {
        val f = Fixture()
        val sink = f.sink()
        val old = f.switch()
        assertFalse(f.router.surfaceLost("forged", old.generation))
        assertFalse(f.router.surfaceLost(old.token, old.generation + 1))
        assertTrue(f.router.state.switching)
        assertTrue(f.router.surfaceLost(old.token, old.generation))
        assertEquals("surface_lost", f.router.state.reason)
        assertEquals(listOf(old.generation to old.token), f.closes)
        assertEquals(listOf(f.router.state.generation), sink.restores)
        assertFalse(f.router.surfaceLost(old.token, old.generation))
        val current = f.switch()
        assertFalse(f.router.surfaceLost(old.token, old.generation))
        assertTrue(f.router.state.switching)
        assertTrue(f.ready(current))
    }

    @Test
    fun `cleanup retires the exact activity and repeated cleanup is idempotent`() {
        val f = Fixture()
        val sink = f.sink()
        val launch = f.switch()
        val surface = f.surface()
        assertTrue(f.ready(launch, surface))
        f.router.cleanup()
        assertEquals(DriverDisplayTarget.CENTER, f.router.state.target)
        assertEquals(listOf(launch.generation to launch.token), f.closes)
        assertEquals(listOf(f.router.state.generation), sink.restores)
        f.router.close()
        assertEquals(1, f.closes.size)
        assertEquals(1, sink.restores.size)
    }

    @Test
    fun `the AAOS manifest keeps the Activity nonexported and in a separate task`() {
        val roots = listOf(File("."), File(".."), File("../.."), File("../../.."), File("../../../.."))
        val manifest = roots.map { File(it, "android/app/src/aaos/AndroidManifest.xml").absoluteFile.normalize() }
            .distinct().single { it.isFile }.readText(Charsets.UTF_8)
        val activity = Regex("<activity\\s+android:name=\"org\\.moonfin\\.nativevideo\\.DriverDisplayActivity\"[^>]*>")
            .find(manifest)?.value ?: throw AssertionError("missing AAOS DriverDisplayActivity")
        assertTrue(activity, activity.contains("android:exported=\"false\""))
        assertTrue(activity, activity.contains("android:taskAffinity=\"\${applicationId}.driver_display\""))
        assertTrue(activity, activity.contains("android:launchMode=\"standard\""))
        assertTrue(activity, activity.contains("android:excludeFromRecents=\"true\""))
    }

    private fun sourceFile(name: String): String = requireNotNull(sourceIfExists(name)) { "source root for $name" }

    private fun sourceIfExists(name: String): String? {
        val relative = "packages/moonfin_native_video/android/src/main/kotlin/org/moonfin/nativevideo/$name"
        val roots = listOf(File("."), File(".."), File("../.."), File("../../.."), File("../../../.."))
        val matches = roots.map { File(it, relative).absoluteFile.normalize() }.distinct().filter { it.isFile }
        assertTrue("source root for $name: $matches", matches.size <= 1)
        return matches.singleOrNull()?.readText(Charsets.UTF_8)
    }
}
