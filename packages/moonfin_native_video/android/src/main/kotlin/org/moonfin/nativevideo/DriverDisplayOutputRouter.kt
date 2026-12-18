package org.moonfin.nativevideo

import android.app.ActivityManager
import android.app.ActivityOptions
import android.content.Context
import android.content.Intent
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Display
import android.view.Surface
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/** The player backend; never substitute a backend when the requested one is absent. */
enum class DriverDisplayTarget(val wire: String) {
    CENTER("center"), DRIVER("driver");
    companion object { fun fromWire(value: String?): DriverDisplayTarget? = entries.firstOrNull { it.wire == value } }
}

enum class DriverDisplayBackend(val wire: String) {
    MEDIA3("media3"), MPV("mpv");
    companion object { fun fromWire(value: String?): DriverDisplayBackend? = entries.firstOrNull { it.wire == value } }
}

interface DriverDisplaySink {
    val isLive: Boolean
    fun attach(surface: Surface, generation: Long, width: Int, height: Int): Boolean
    fun restoreCenter(generation: Long)
}

data class DriverDisplayState(
    val target: DriverDisplayTarget = DriverDisplayTarget.CENTER,
    val available: Boolean = false,
    val generation: Long = 0,
    val reason: String = "center",
    val displayId: Int? = null,
    val width: Int? = null,
    val height: Int? = null,
    val switching: Boolean = false,
) {
    fun toEvent(): Map<String, Any?> = buildMap {
        put("target", target.wire)
        put("available", available)
        put("generation", generation)
        put("reason", reason)
        if (available) {
            displayId?.let { put("displayId", it) }
            width?.let { put("width", it) }
            height?.let { put("height", it) }
        }
    }
}

/** Owns only output routing; playback and center controls stay with the existing player. */
class DriverDisplayOutputRouter(
    private val inventory: () -> DriverDisplayQualification,
    private val launchAllowed: (Int) -> Boolean,
    private val launch: (DriverDisplayCandidate, Long, String) -> Boolean,
    private val close: (Long, String) -> Unit,
    private val publish: (DriverDisplayState) -> Unit = {},
    private val tokenFactory: () -> String = { UUID.randomUUID().toString() },
    private val surfaceValid: (Surface) -> Boolean = { it.isValid },
) {
    private data class Pending(
        val candidate: DriverDisplayCandidate,
        val backend: DriverDisplayBackend,
        val sink: DriverDisplaySink,
        val generation: Long,
        val token: String,
    )

    private val sinks = mutableMapOf<DriverDisplayBackend, DriverDisplaySink>()
    private var pending: Pending? = null
    private var attached: Surface? = null
    private var observed: Surface? = null
    private var last: DriverDisplayState = DriverDisplayState()

    val state: DriverDisplayState get() = synchronized(this) { last }

    @Synchronized
    fun registerSink(backend: DriverDisplayBackend, sink: DriverDisplaySink) {
        sinks[backend] = sink
    }

    fun registerSink(backend: String, sink: DriverDisplaySink) {
        DriverDisplayBackend.fromWire(backend)?.let { registerSink(it, sink) }
    }

    @Synchronized
    fun unregisterSink(backend: DriverDisplayBackend, sink: DriverDisplaySink) {
        if (sinks[backend] !== sink) return
        sinks.remove(backend)
        val current = pending
        if (current != null && current.backend == backend && current.sink === sink) {
            fail(current, "sink_unavailable", qualification())
        }
    }

    fun unregisterSink(backend: String, sink: DriverDisplaySink) {
        DriverDisplayBackend.fromWire(backend)?.let { unregisterSink(it, sink) }
    }

    @Synchronized
    fun probe(): DriverDisplayState {
        val qualified = qualification()
        val current = pending
        if (current != null) {
            if (!qualified.available) return fail(current, qualified.reason, qualified)
            if (qualified.candidate?.displayId != current.candidate.displayId) {
                return fail(current, "target_changed", qualified)
            }
            if (!sameGeometry(current.candidate, qualified.candidate)) {
                return fail(current, "target_changed", qualified)
            }
            if (!live(current.sink) || sinks[current.backend] !== current.sink) {
                return fail(current, "sink_unavailable", qualified)
            }
            return emit(stateForCurrent(qualified))
        }
        return emit(center(qualified, if (qualified.available) "center" else qualified.reason))
    }

    @Synchronized
    fun switch(target: DriverDisplayTarget, backend: DriverDisplayBackend): DriverDisplayState {
        if (target == DriverDisplayTarget.CENTER) return restoreCenter()
        val qualified = qualification()
        val current = pending
        if (current != null) {
            if (!qualified.available) return fail(current, qualified.reason, qualified)
            if (qualified.candidate?.displayId != current.candidate.displayId ||
                !sameGeometry(current.candidate, qualified.candidate)) {
                return fail(current, "target_changed", qualified)
            }
            if (current.backend == backend && sinks[backend] === current.sink && live(current.sink)) {
                return emit(stateForCurrent(qualified))
            }
            // A different backend must not inherit the old backend's surface/token.
            fail(current, "center", qualified)
        }
        if (!qualified.available) return emit(center(qualified, qualified.reason))
        val candidate = qualified.candidate ?: return emit(center(qualified, "not_found"))
        val sink = sinks[backend]
        if (sink == null || !live(sink)) return emit(center(qualified, "sink_unavailable"))
        val nextGeneration = ++generation
        val token = try { tokenFactory().takeIf { it.isNotBlank() } } catch (_: Throwable) { null }
            ?: return emit(center(qualified, "launch_failed"))
        val next = Pending(candidate, backend, sink, nextGeneration, token)
        pending = next
        attached = null
        observed = null
        emit(stateForCurrent(qualified))
        val started = try { launch(candidate, nextGeneration, token) } catch (_: Throwable) { false }
        // The injected launch may synchronously invoke a surface callback or restore.
        if (pending !== next) return last
        if (!started) return fail(next, "launch_failed", qualified)
        return last
    }

    @Synchronized
    fun restoreCenter(): DriverDisplayState {
        val current = pending
        if (current == null) return last.target.takeIf { it == DriverDisplayTarget.CENTER }?.let { last }
            ?: emit(center(DriverDisplayQualification(last.available, last.reason), "center"))
        return fail(current, "center", qualification())
    }

    @Synchronized
    fun surfaceReady(
        token: String,
        generation: Long,
        displayId: Int,
        surface: Surface,
        width: Int,
        height: Int,
    ): Boolean {
        val current = pending ?: return false
        if (current.token != token || current.generation != generation || current.candidate.displayId != displayId) return false
        if (attached != null) return false
        if (width != current.candidate.width || height != current.candidate.height || width <= 0 || height <= 0) return false
        if (observed != null && observed !== surface) return false
        if (!valid(surface)) return false
        observed = surface
        val qualified = qualification()
        if (!qualified.available) { fail(current, qualified.reason, qualified); return false }
        if (qualified.candidate?.displayId != displayId || !sameGeometry(current.candidate, qualified.candidate)) {
            fail(current, "target_changed", qualified); return false
        }
        if (!live(current.sink) || sinks[current.backend] !== current.sink) {
            fail(current, "sink_unavailable", qualified); return false
        }
        val accepted = try { current.sink.attach(surface, generation, width, height) } catch (_: Throwable) { false }
        if (pending !== current) return false
        if (!accepted) { fail(current, "attach_failed", qualified); return false }
        attached = surface
        emit(stateForCurrent(qualified))
        return true
    }

    @Synchronized
    fun surfaceDestroyed(token: String, generation: Long, displayId: Int, surface: Surface): Boolean {
        val current = pending ?: return false
        if (current.token != token || current.generation != generation || current.candidate.displayId != displayId) return false
        if (attached !== surface && (attached != null || observed !== surface)) return false
        fail(current, "surface_lost", qualification())
        return true
    }

    /** Used when an exact Activity disappears before it could deliver a surface. */
    @Synchronized
    fun surfaceLost(token: String, generation: Long): Boolean {
        val current = pending ?: return false
        if (current.token != token || current.generation != generation) return false
        fail(current, "surface_lost", qualification())
        return true
    }

    @Synchronized
    fun isCurrent(token: String, generation: Long, displayId: Int): Boolean {
        val current = pending ?: return false
        return current.token == token && current.generation == generation && current.candidate.displayId == displayId
    }

    @Synchronized
    fun currentBackend(): DriverDisplayBackend? = pending?.backend

    @Synchronized
    fun close(): DriverDisplayState = restoreCenter()

    fun cleanup(): DriverDisplayState = close()

    private var generation = 0L

    private fun qualification(): DriverDisplayQualification = try {
        DriverDisplayInventory.admitLaunch(inventory(), launchAllowed)
    } catch (_: Throwable) {
        DriverDisplayQualification(false, "not_found")
    }

    private fun sameGeometry(a: DriverDisplayCandidate, b: DriverDisplayCandidate?): Boolean =
        b != null && a.width == b.width && a.height == b.height

    private fun live(sink: DriverDisplaySink): Boolean = try { sink.isLive } catch (_: Throwable) { false }
    private fun valid(surface: Surface): Boolean = try { surfaceValid(surface) } catch (_: Throwable) { false }

    private fun stateForCurrent(qualified: DriverDisplayQualification): DriverDisplayState {
        val current = checkNotNull(pending)
        val switching = attached == null
        return state(DriverDisplayTarget.DRIVER, qualified, if (switching) "switching" else "ready", current.generation, switching)
    }

    private fun center(qualified: DriverDisplayQualification, reason: String): DriverDisplayState =
        state(DriverDisplayTarget.CENTER, qualified, reason, generation)

    private fun state(
        target: DriverDisplayTarget,
        qualified: DriverDisplayQualification,
        reason: String,
        generation: Long,
        switching: Boolean = false,
    ): DriverDisplayState = DriverDisplayState(
        target, qualified.available, generation, reason,
        qualified.candidate?.displayId, qualified.candidate?.width, qualified.candidate?.height, switching,
    )

    private fun fail(current: Pending, reason: String, qualified: DriverDisplayQualification): DriverDisplayState {
        if (pending !== current) return last
        pending = null
        attached = null
        observed = null
        ++generation
        try { current.sink.restoreCenter(generation) } catch (_: Throwable) { /* still retire the Activity */ }
        try { close(current.generation, current.token) } catch (_: Throwable) { /* fencing is independent of Activity cleanup */ }
        return emit(center(qualified, reason))
    }

    private fun emit(next: DriverDisplayState): DriverDisplayState {
        if (last != next) {
            last = next
            try { publish(next) } catch (_: Throwable) { /* a detached messenger cannot strand output */ }
        }
        return last
    }

    companion object {
        val shared: DriverDisplayOutputRouter get() = DriverDisplayRuntime.router
        fun registerSink(backend: DriverDisplayBackend, sink: DriverDisplaySink) = DriverDisplayRuntime.registerSink(backend, sink)
        fun unregisterSink(backend: DriverDisplayBackend, sink: DriverDisplaySink) = DriverDisplayRuntime.unregisterSink(backend, sink)
        fun registerSink(backend: String, sink: DriverDisplaySink) = DriverDisplayRuntime.registerSink(backend, sink)
        fun unregisterSink(backend: String, sink: DriverDisplaySink) = DriverDisplayRuntime.unregisterSink(backend, sink)
    }
}

/** Process-owned Android adapter; an engine can attach/detach without replacing the router. */
object DriverDisplayRuntime {
    private val main = Handler(Looper.getMainLooper())
    private var context: Context? = null
    private var listener: DisplayManager.DisplayListener? = null
    @Volatile private var channel: DriverDisplayChannel? = null
    private var subtitle: FrameLayout? = null
    private var subtitleBridgeBound = false
    private val subtitleListeners = mutableSetOf<(FrameLayout?) -> Unit>()

    val router = DriverDisplayOutputRouter(
        inventory = { context?.let { DriverDisplayAndroid.inventory(it) } ?: DriverDisplayQualification(false, "not_found") },
        launchAllowed = { id -> context?.let { DriverDisplayAndroid.launchAllowed(it, id) } == true },
        launch = { candidate, generation, token -> context?.let { DriverDisplayAndroid.launch(it, candidate, generation, token) } == true },
        close = { generation, token -> DriverDisplayActivity.close(generation, token) },
        publish = { state -> channel?.publish(state) },
    )

    @Synchronized
    fun attach(context: Context, messenger: BinaryMessenger): DriverDisplayChannel {
        val app = context.applicationContext
        if (this.context == null) this.context = app
        channel?.dispose()
        val next = DriverDisplayChannel(messenger, router)
        channel = next
        if (listener == null) {
            val displayListener = object : DisplayManager.DisplayListener {
                override fun onDisplayAdded(displayId: Int) = refresh()
                override fun onDisplayRemoved(displayId: Int) = refresh()
                override fun onDisplayChanged(displayId: Int) = refresh()
                private fun refresh() { main.post { router.probe() } }
            }
            try {
                (app.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager)?.registerDisplayListener(displayListener, main)
                listener = displayListener
            } catch (_: Throwable) { /* explicit probe remains available */ }
        }
        return next
    }

    @Synchronized
    fun detach(owner: DriverDisplayChannel, closeOutput: Boolean = true) {
        if (channel !== owner) return
        owner.dispose()
        channel = null
        listener?.let { listener ->
            try { (context?.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager)?.unregisterDisplayListener(listener) } catch (_: Throwable) { }
        }
        listener = null
        if (closeOutput) router.close()
    }

    fun registerSink(backend: String, sink: DriverDisplaySink) = router.registerSink(backend, sink)
    fun unregisterSink(backend: String, sink: DriverDisplaySink) = router.unregisterSink(backend, sink)
    fun registerSink(backend: DriverDisplayBackend, sink: DriverDisplaySink) = router.registerSink(backend, sink)
    fun unregisterSink(backend: DriverDisplayBackend, sink: DriverDisplaySink) = router.unregisterSink(backend, sink)

    fun setSubtitleCanvas(canvas: FrameLayout?) {
        val media3 = canvas != null && router.currentBackend() == DriverDisplayBackend.MEDIA3
        val (notifyBridge, listeners) = synchronized(this) {
            subtitle = canvas
            if (media3) subtitleBridgeBound = true
            val notify = subtitleBridgeBound
            if (canvas == null) subtitleBridgeBound = false
            notify to subtitleListeners.toList()
        }
        // The bridge is independently owned; the optional seam also lets this packet compile
        // against upstream while allowing the integrated player to move only its subtitles.
        if (notifyBridge) {
            runCatching {
                Media3Bridge::class.java.getMethod("setDriverSubtitleCanvas", FrameLayout::class.java)
                    .invoke(Media3Bridge, canvas)
            }
        }
        listeners.forEach { listener -> try { listener(canvas) } catch (_: Throwable) { } }
    }

    fun clearSubtitleCanvas(canvas: FrameLayout) {
        val clear = synchronized(this) { subtitle === canvas }
        if (clear) setSubtitleCanvas(null)
    }

    @Synchronized
    fun subtitleCanvas(): FrameLayout? = subtitle

    @Synchronized
    fun observeSubtitleCanvas(listener: (FrameLayout?) -> Unit): () -> Unit {
        subtitleListeners.add(listener)
        listener(subtitle)
        return { synchronized(this) { subtitleListeners.remove(listener) } }
    }
}

/** The Dart API uses a MethodChannel for both requests and native stateChanged events. */
class DriverDisplayChannel(messenger: BinaryMessenger, private val router: DriverDisplayOutputRouter) {
    private val channel = MethodChannel(messenger, "moonfin/driver_display")

    init { channel.setMethodCallHandler(::handle) }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "probe" -> result.success(router.probe().toEvent())
            "switch" -> {
                val args = call.arguments as? Map<*, *>
                val target = DriverDisplayTarget.fromWire(args?.get("target") as? String)
                val backend = DriverDisplayBackend.fromWire(args?.get("backend") as? String)
                if (target == null || backend == null) {
                    result.error("INVALID_ARGUMENT", "Expected target center/driver and backend media3/mpv", null)
                } else result.success(router.switch(target, backend).toEvent())
            }
            "restoreCenter" -> result.success(router.restoreCenter().toEvent())
            else -> result.notImplemented()
        }
    }

    internal fun publish(state: DriverDisplayState) { channel.invokeMethod("stateChanged", state.toEvent()) }
    internal fun dispose() { channel.setMethodCallHandler(null) }
}

/** Public Android APIs only: no private display/Activity launch fallback. */
internal object DriverDisplayAndroid {
    fun inventory(context: Context): DriverDisplayQualification {
        val manager = context.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
            ?: return DriverDisplayQualification(false, "not_found")
        val displays = manager.displays.mapNotNull { display ->
            try {
                val size = Point()
                if (Build.VERSION.SDK_INT >= 17) display.getRealSize(size)
                if (size.x <= 0 || size.y <= 0) {
                    val mode = if (Build.VERSION.SDK_INT >= 23) display.mode else null
                    size.x = mode?.physicalWidth ?: 0
                    size.y = mode?.physicalHeight ?: 0
                }
                DriverDisplayCandidate(
                    display.displayId, size.x, size.y,
                    valid = display.isValid,
                    on = if (Build.VERSION.SDK_INT >= 20) display.state == Display.STATE_ON else true,
                    privateDisplay = if (Build.VERSION.SDK_INT >= 19) (display.flags and Display.FLAG_PRIVATE) != 0 else false,
                )
            } catch (_: Throwable) { null }
        }
        return DriverDisplayInventory.qualify(Build.PRODUCT, displays)
    }

    fun intent(context: Context): Intent = Intent(context, DriverDisplayActivity::class.java)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)

    fun launchAllowed(context: Context, displayId: Int): Boolean {
        if (displayId == 0 || Build.VERSION.SDK_INT < 29) return false
        val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return false
        return runCatching { manager.isActivityStartAllowedOnDisplay(context, displayId, intent(context)) }.getOrDefault(false)
    }

    fun launch(context: Context, candidate: DriverDisplayCandidate, generation: Long, token: String): Boolean {
        if (Build.VERSION.SDK_INT < 29 || !launchAllowed(context, candidate.displayId)) return false
        val intent = intent(context).putExtra(DriverDisplayActivity.EXTRA_DISPLAY_ID, candidate.displayId)
            .putExtra(DriverDisplayActivity.EXTRA_GENERATION, generation)
            .putExtra(DriverDisplayActivity.EXTRA_TOKEN, token)
            .putExtra(DriverDisplayActivity.EXTRA_WIDTH, candidate.width)
            .putExtra(DriverDisplayActivity.EXTRA_HEIGHT, candidate.height)
        val options = ActivityOptions.makeBasic().setLaunchDisplayId(candidate.displayId)
        if (options.launchDisplayId != candidate.displayId) return false
        context.startActivity(intent, options.toBundle())
        return true
    }
}
