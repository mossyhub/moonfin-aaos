package org.moonfin.nativevideo

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout

/** Output-only window on the exact public driver display. Center owns touch and focus. */
class DriverDisplayActivity : Activity() {
    private data class Credentials(val displayId: Int, val generation: Long, val token: String, val width: Int, val height: Int)
    @Volatile private var credentials: Credentials? = null
    private var surfaceView: SurfaceView? = null
    private var callback: SurfaceHolder.Callback? = null
    private var canvas: FrameLayout? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE)
        window.clearFlags(WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= 30) window.setDecorFitsSystemWindows(false)
        window.decorView.setBackgroundColor(Color.BLACK)
        window.decorView.isFocusable = false
        window.decorView.isFocusableInTouchMode = false
        bind(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val old = credentials
        if (old != null && !same(old, read(intent))) {
            unbind()
            synchronized(activities) { if (activities[old.token] === this) activities.remove(old.token) }
            if (old.token.isNotBlank()) DriverDisplayRuntime.router.surfaceLost(old.token, old.generation)
        }
        bind(intent)
    }

    override fun onDestroy() {
        val current = credentials
        unbind()
        if (current != null && physicalDisplayId() == current.displayId) {
            DriverDisplayRuntime.router.surfaceLost(current.token, current.generation)
        }
        synchronized(activities) { current?.token?.let { if (activities[it] === this) activities.remove(it) } }
        super.onDestroy()
    }

    private fun bind(intent: Intent) {
        val current = read(intent)
        if (current == null || current.displayId == 0 || current.width != 2000 || current.height != 810 ||
            !DriverDisplayRuntime.router.isCurrent(current.token, current.generation, current.displayId)) {
            finish()
            return
        }
        if (physicalDisplayId() != current.displayId) {
            DriverDisplayRuntime.router.surfaceLost(current.token, current.generation)
            finish()
            return
        }
        if (same(credentials, current)) return
        credentials = current
        synchronized(activities) { activities[current.token] = this }
        val container = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            isFocusable = false
            isFocusableInTouchMode = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            layoutParams = FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT)
        }
        val view = SurfaceView(this).apply {
            isFocusable = false
            isFocusableInTouchMode = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            layoutParams = FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT)
            holder.setFormat(android.graphics.PixelFormat.RGBA_8888)
            holder.setFixedSize(current.width, current.height)
        }
        val subtitleCanvas = FrameLayout(this).apply {
            isFocusable = false
            isFocusableInTouchMode = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            layoutParams = FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT)
        }
        val holderCallback = object : SurfaceHolder.Callback {
            var boundSurface: Surface? = null
            override fun surfaceCreated(holder: SurfaceHolder) {
                if (credentials != current || physicalDisplayId() != current.displayId) return
                boundSurface = holder.surface
            }
            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                if (credentials != current || physicalDisplayId() != current.displayId) return
                val live = holder.surface ?: return
                boundSurface = live
                if (!live.isValid) return
                if (!DriverDisplayRuntime.router.surfaceReady(current.token, current.generation, current.displayId, live, width, height)) {
                    if (!DriverDisplayRuntime.router.isCurrent(current.token, current.generation, current.displayId)) finish()
                }
            }
            override fun surfaceDestroyed(holder: SurfaceHolder) {
                val lost = boundSurface ?: holder.surface
                if (lost != null && physicalDisplayId() == current.displayId) {
                    DriverDisplayRuntime.router.surfaceDestroyed(current.token, current.generation, current.displayId, lost)
                }
                boundSurface = null
            }
        }
        view.holder.addCallback(holderCallback)
        container.addView(view)
        container.addView(subtitleCanvas)
        surfaceView = view
        callback = holderCallback
        canvas = subtitleCanvas
        setContentView(container)
        DriverDisplayRuntime.setSubtitleCanvas(subtitleCanvas)
    }

    private fun unbind() {
        val view = surfaceView
        val holderCallback = callback
        if (view != null && holderCallback != null) view.holder.removeCallback(holderCallback)
        canvas?.let { DriverDisplayRuntime.clearSubtitleCanvas(it) }
        callback = null
        surfaceView = null
        canvas = null
    }

    private fun physicalDisplayId(): Int = try {
        if (Build.VERSION.SDK_INT >= 30) display?.displayId ?: -1
        else (getSystemService(Context.WINDOW_SERVICE) as? WindowManager)?.defaultDisplay?.displayId ?: -1
    } catch (_: Throwable) { -1 }

    private fun read(intent: Intent?): Credentials? {
        intent ?: return null
        val id = intent.getIntExtra(EXTRA_DISPLAY_ID, -1)
        val generation = intent.getLongExtra(EXTRA_GENERATION, 0)
        val token = intent.getStringExtra(EXTRA_TOKEN).orEmpty()
        val width = intent.getIntExtra(EXTRA_WIDTH, 0)
        val height = intent.getIntExtra(EXTRA_HEIGHT, 0)
        if (id <= 0 || generation <= 0 || token.isBlank() || width <= 0 || height <= 0) return null
        return Credentials(id, generation, token, width, height)
    }

    private fun same(a: Credentials?, b: Credentials?): Boolean = a != null && a == b

    companion object {
        const val EXTRA_DISPLAY_ID = "moonfin.driver_display.display_id"
        const val EXTRA_GENERATION = "moonfin.driver_display.generation"
        const val EXTRA_TOKEN = "moonfin.driver_display.token"
        const val EXTRA_WIDTH = "moonfin.driver_display.width"
        const val EXTRA_HEIGHT = "moonfin.driver_display.height"
        private val activities = mutableMapOf<String, DriverDisplayActivity>()

        fun close(generation: Long, token: String) {
            val activity = synchronized(activities) { activities[token] }
            if (activity?.credentials?.generation == generation) activity?.finish()
        }

        fun currentSubtitleCanvas(): FrameLayout? = DriverDisplayRuntime.subtitleCanvas()
    }
}
