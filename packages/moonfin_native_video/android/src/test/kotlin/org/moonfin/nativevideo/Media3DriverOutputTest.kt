package org.moonfin.nativevideo

import android.graphics.SurfaceTexture
import android.view.Surface
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.media3.common.MediaItem
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.lang.reflect.Proxy
import java.io.File

/** The production fence is deliberately a pure seam; it has no Android/Exo dependency. */
private class Fence {
    private val type = try {
        Class.forName("org.moonfin.nativevideo.Media3DriverOutputFence")
    } catch (_: ClassNotFoundException) {
        fail("missing pure seam Media3DriverOutputFence (owned by Media3 implementation)")
        throw AssertionError()
    }
    private val instance = type.getDeclaredConstructor().newInstance()

    private fun call(name: String, generation: Long? = null): Any? {
        val method = if (generation == null) type.getMethod(name) else type.getMethod(name, java.lang.Long.TYPE)
        return if (generation == null) method.invoke(instance) else method.invoke(instance, generation)
    }

    fun attach(generation: Long) = call("attach", generation) as Boolean
    fun restore(generation: Long) = call("restore", generation) as Boolean
    fun isLive() = call("isLive") as Boolean
    fun canReleaseForPause() = call("canReleaseForPause") as Boolean
    fun canReleaseForCenterDetach() = call("canReleaseForCenterDetach") as Boolean
    fun canReleaseForUserLeave() = call("canReleaseForUserLeave") as Boolean
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class Media3DriverOutputTest {
    private class Result : MethodChannel.Result {
        var successes = 0
        var error: String? = null
        override fun success(result: Any?) { successes++ }
        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            error = "$errorCode:$errorMessage"
        }
        override fun notImplemented() { error = "notImplemented" }
    }

    private class Fixture {
        val context = RuntimeEnvironment.getApplication()
        // The preview role avoids the main display-rate listener; it is still a
        // real video view and owns a real ExoPlayer and center SurfaceView.
        val view = Media3VideoView(context, platformViewId = -1, role = "preview")
        val root = view.getView() as FrameLayout
        val center = root.getChildAt(0) as SurfaceView
        val primary = root.getChildAt(3)
        val secondary = root.getChildAt(4)
        val primaryParent = primary.parent
        val secondaryParent = secondary.parent
        val ass by lazy { (primary as ViewGroup).let { parent ->
            (0 until parent.childCount).map { parent.getChildAt(it) }.first { it is MoonfinAssOverlayView }
        } }
        val cover = root.getChildAt(2)
        val texture = SurfaceTexture(1)
        val surface = Surface(texture)
        val texture2 = SurfaceTexture(2)
        val surface2 = Surface(texture2)
        val driverCanvas = FrameLayout(context)

        fun field(name: String): Any? = Media3VideoView::class.java.getDeclaredField(name)
            .apply { isAccessible = true }.get(view)

        fun player() = field("player") as ExoPlayer

        val surfaceEvents = mutableListOf<String>()

        fun spySurfaces(): ExoPlayer {
            val raw = player()
            val proxy = Proxy.newProxyInstance(ExoPlayer::class.java.classLoader, arrayOf(ExoPlayer::class.java)) { proxy, method, args ->
                when (method.name) {
                    "equals" -> proxy === args?.get(0)
                    "hashCode" -> System.identityHashCode(proxy)
                    "toString" -> "spy:${raw.javaClass.simpleName}"
                    else -> {
                        when (method.name) {
                            "setVideoSurface" -> surfaceEvents += if (args?.get(0) === surface) "surface:driver1" else "surface:driver2"
                            "setVideoSurfaceView" -> if (args?.get(0) === center) surfaceEvents += "view:center"
                            "clearVideoSurface", "clearVideoSurfaceView" -> surfaceEvents += "clear:${method.name}"
                        }
                        try { method.invoke(raw, *(args ?: emptyArray())) } catch (failure: InvocationTargetException) { throw failure.targetException }
                    }
                }
            } as ExoPlayer
            Media3VideoView::class.java.getDeclaredField("player").apply { isAccessible = true }.set(view, proxy)
            return proxy
        }

        fun api(name: String, vararg types: Class<*>): Method = try {
            Media3VideoView::class.java.getDeclaredMethod(name, *types).apply { isAccessible = true }
        } catch (_: NoSuchMethodException) {
            fail("missing Media3VideoView.$name; production must wire the driver sink to the current view")
            throw AssertionError()
        }

        fun invoke(method: Method, vararg args: Any?): Any? = try {
            method.invoke(view, *args)
        } catch (failure: InvocationTargetException) {
            throw failure.targetException
        }

        fun attach(generation: Long, target: Surface = surface) {
            invoke(api("attachDriverOutput", java.lang.Long.TYPE, Surface::class.java, java.lang.Integer.TYPE, java.lang.Integer.TYPE), generation, target, 2000, 810)
        }

        fun restore(generation: Long) {
            invoke(api("restoreCenter", java.lang.Long.TYPE), generation)
        }

        fun canvas() {
            invoke(api("setDriverSubtitleCanvas", FrameLayout::class.java), driverCanvas)
        }

        fun control(name: String, args: Any? = null) {
            val result = Result()
            view.handleControlCall(MethodCall(name, args), result)
            assertEquals("$name: ${result.error}", null, result.error)
            assertEquals(1, result.successes)
        }

        fun detached() {
            val listener = field("containerView") as View
            // The real listener is registered on the production view. Drive the
            // same boundary used by Android, without attaching a Flutter host.
            val field = View::class.java.getDeclaredField("mListenerInfo")
            field.isAccessible = true
            val info = field.get(listener) ?: fail("center view has no listener info")
            val listeners = info.javaClass.getDeclaredField("mOnAttachStateChangeListeners")
                .apply { isAccessible = true }.get(info) as List<*>
            listeners.filterIsInstance<View.OnAttachStateChangeListener>().forEach { it.onViewDetachedFromWindow(listener) }
        }

        fun dispose() {
            view.dispose()
            shadowOf(android.os.Looper.getMainLooper()).idle()
            surface.release()
            texture.release()
            surface2.release()
            texture2.release()
        }
    }

    private fun source(name: String, optional: Boolean = false): String {
        val base = "org/moonfin/nativevideo/$name"
        var dir = File(System.getProperty("user.dir"))
        repeat(6) {
            for (prefix in listOf("packages/moonfin_native_video/android/src/main/kotlin/", "android/src/main/kotlin/", "src/main/kotlin/")) {
                val candidate = File(dir, prefix + base)
                if (candidate.isFile) return candidate.readText()
            }
            dir = dir.parentFile ?: return@repeat
        }
        if (optional) return ""
        fail("cannot locate $name from ${System.getProperty("user.dir")}")
        throw AssertionError()
    }

    @Test fun existingProductionWiresPauseDetachAndSinkWithoutReplacingThePlayer() {
        val view = source("Media3VideoView.kt")
        val bridge = source("Media3Bridge.kt")
        val output = source("Media3DriverOutput.kt", optional = true)
        val wiring = "$view\n$output"
        assertTrue("appPaused must consult the driver fence", view.contains("canReleaseForPause"))
        assertTrue("center detach must consult the driver fence", view.contains("canReleaseForCenterDetach"))
        assertTrue("actual user leave must not be suppressed", view.contains("canReleaseForUserLeave"))
        assertTrue("the existing ExoPlayer surface must move", wiring.contains("setVideoSurface(surface)"))
        assertTrue("the bridge must register the Media3 sink", bridge.contains("registerSink("))
        assertTrue("the router kind is media3", bridge.contains("\"media3\""))
    }

    @Test fun fenceStartsInCenterAndPausingIsNotFenced() {
        val fence = Fence()
        assertFalse(fence.isLive())
        assertTrue(fence.canReleaseForPause())
        assertTrue(fence.canReleaseForCenterDetach())
        assertTrue(fence.canReleaseForUserLeave())
    }

    @Test fun fenceOnlyGuardsCenterDetachAndPauseForTheLiveDriver() {
        val fence = Fence()
        assertTrue(fence.attach(10))
        assertTrue(fence.isLive())
        assertFalse(fence.canReleaseForPause())
        assertFalse(fence.canReleaseForCenterDetach())
        assertTrue(fence.canReleaseForUserLeave())
        assertFalse(fence.restore(9))
        assertTrue(fence.isLive())
        assertTrue(fence.restore(10))
        assertFalse(fence.isLive())
        assertTrue(fence.canReleaseForPause())
        assertTrue(fence.canReleaseForCenterDetach())
        assertFalse(fence.attach(10))
    }

    @Test fun fenceRepeatedSwitchesFenceStaleGenerationsAndAnExplicitRestoreBeforeAttach() {
        val fence = Fence()
        assertTrue(fence.attach(2))
        assertTrue(fence.attach(3))
        assertFalse(fence.attach(2))
        assertFalse(fence.restore(2))
        assertTrue(fence.isLive())
        assertTrue(fence.restore(3))
        assertTrue(fence.restore(4))
        assertFalse(fence.attach(4))
        assertTrue(fence.attach(5))
        assertTrue(fence.isLive())
    }

    @Test fun actualViewAppPausedReleasesWithoutADriverAndNotWhileDriverOwnsOutput() {
        val f = Fixture()
        try {
            assertTrue(f.view.isPlayerLive())
            f.control("appPaused")
            assertFalse("the existing real appPaused release must remain for center output", f.view.isPlayerLive())
            f.view.ensurePlayerAlive()
            val player = f.player()
            f.attach(10)
            f.control("appPaused")
            assertTrue("the driver launch's appPaused must not release the active player", f.view.isPlayerLive())
            assertSame(player, f.player())
            f.restore(10)
            f.control("appPaused")
            assertFalse(f.view.isPlayerLive())
        } finally { f.dispose() }
    }

    @Test fun actualViewCenterDetachWhileOwnedDoesNotReleaseButUserLeaveDoes() {
        val f = Fixture()
        try {
            val player = f.player()
            f.attach(20)
            f.detached()
            assertTrue(f.view.isPlayerLive())
            assertSame(player, f.player())
            // Real user leave is an explicit lifecycle boundary, not a generic
            // appPaused or center detach callback.
            f.control("appUserLeave")
            assertFalse(f.view.isPlayerLive())
        } finally { f.dispose() }
    }

    @Test fun actualViewSwitchesCenterDriverCenterWithoutRecreatingPlayerOrReloading() {
        val f = Fixture()
        try {
            val player = f.player()
            player.setMediaItem(MediaItem.fromUri("https://example.invalid/movie.mp4"), 123_000L)
            player.seekTo(123_000L)
            player.playWhenReady = true
            val position = player.currentPosition
            val selection = player.trackSelectionParameters
            val media = player.currentMediaItem
            assertEquals(123_000L, position)
            f.attach(30)
            assertSame(player, f.player())
            assertEquals(position, player.currentPosition)
            assertTrue(player.playWhenReady)
            assertSame(selection, player.trackSelectionParameters)
            assertSame(media, player.currentMediaItem)
            assertEquals(View.VISIBLE, f.cover.visibility)
            f.restore(30)
            assertSame(player, f.player())
            assertEquals(position, player.currentPosition)
            assertTrue(player.playWhenReady)
            assertSame(selection, player.trackSelectionParameters)
            assertSame(media, player.currentMediaItem)
            assertTrue(f.view.isPlayerLive())
        } finally { f.dispose() }
    }

    @Test fun actualViewStaleGenerationCannotRestoreOrReplaceCurrentDriver() {
        val f = Fixture()
        try {
            val player = f.spySurfaces()
            f.attach(40)
            f.attach(41, f.surface2)
            f.restore(40)
            f.attach(40)
            assertSame(player, f.player())
            assertTrue(f.view.isPlayerLive())
            assertEquals(listOf("surface:driver1", "surface:driver2"), f.surfaceEvents.filter { it.startsWith("surface:") })
            assertEquals(View.VISIBLE, f.cover.visibility)
            f.restore(41)
            assertSame(player, f.player())
            assertEquals("view:center", f.surfaceEvents.last())
        } finally { f.dispose() }
    }

    @Test fun actualViewSubtitleAndSingleAssOwnerMoveToDriverAndRestoreToExactCenterParents() {
        val f = Fixture()
        try {
            assertNotNull(f.ass)
            assertSame(f.primary, f.ass.parent)
            f.canvas()
            f.attach(50)
            assertSame(f.driverCanvas, f.primary.parent)
            assertSame(f.driverCanvas, f.secondary.parent)
            assertSame(f.primary, f.ass.parent)
            assertSame(f.ass, f.field("assOverlayView"))
            assertEquals(1, (f.primary as ViewGroup).let { parent -> (0 until parent.childCount).count { parent.getChildAt(it) is MoonfinAssOverlayView } })
            f.restore(50)
            assertSame(f.primaryParent, f.primary.parent)
            assertSame(f.secondaryParent, f.secondary.parent)
            assertSame(f.primary, f.ass.parent)
            assertSame(f.ass, f.field("assOverlayView"))
            assertEquals(1, (f.primary as ViewGroup).let { parent -> (0 until parent.childCount).count { parent.getChildAt(it) is MoonfinAssOverlayView } })
        } finally { f.dispose() }
    }

    @Test fun actualViewExplicitStopReleasesTheDriverAndSamePlayerIsNotReplaced() {
        val f = Fixture()
        try {
            val player = f.player()
            f.attach(60)
            f.control("stop")
            assertSame(player, f.player())
            assertFalse(player.playWhenReady)
            assertEquals(null, player.currentMediaItem)
            assertFalse(f.view.isPlayerLive())
        } finally { f.dispose() }
    }
}
