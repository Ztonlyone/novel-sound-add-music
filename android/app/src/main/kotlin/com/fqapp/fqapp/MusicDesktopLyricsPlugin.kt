package com.fqapp.fqapp

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.text.TextPaint
import android.text.TextUtils
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

/** 桌面歌词通道名（Dart 侧：lib/services/music_desktop_lyrics.dart）。 */
private const val MUSIC_DESKTOP_LYRICS_CHANNEL = "fqapp/music_desktop_lyrics"
private const val MUSIC_DESKTOP_LYRICS_EVENTS_CHANNEL = "fqapp/music_desktop_lyrics/events"
private const val MUSIC_DESKTOP_LYRICS_LOG_TAG = "MusicDesktopLyrics"

/** 悬浮窗布局/绘制常量（dp 或 sp）。 */
private const val PADDING_H_DP = 14f
private const val PADDING_V_DP = 8f
private const val ROW_GAP_DP = 6f
private const val CORNER_RADIUS_DP = 14f
private const val MIN_PANEL_WIDTH_DP = 96f
private const val CLOSE_HOTSPOT_DP = 36f
// 关闭按钮独立右列：36dp 热区 + 4dp 间隙；行文本只在扣除该列后的内容区内居中。
private const val CLOSE_RESERVE_DP = 40f
private const val MIN_VISIBLE_DP = 48f
private const val MIN_CURRENT_FONT_SP = 12f
private const val NEXT_FONT_SCALE = 0.68f
private const val THIRD_FONT_SCALE = 0.58f
private const val DEFAULT_FONT_SIZE = 20f
private const val MIN_FONT_SP = 8f
private const val MAX_FONT_SP = 48f
private const val MAX_PANEL_HEIGHT_RATIO = 0.6f
private const val DEFAULT_KARAOKE_GRADIENT = true
private const val DEFAULT_LINE_COUNT = 2
private const val MIN_LINE_COUNT = 1
private const val MAX_LINE_COUNT = 3
private const val DEFAULT_POSITION = "top"
private const val POSITION_TOP = "top"
private const val POSITION_CENTER = "center"
private const val POSITION_BOTTOM = "bottom"
private const val POSITION_TOP_MARGIN_DP = 8f
private const val POSITION_BOTTOM_MARGIN_DP = 12f
private const val PANEL_MARGIN_DP = 32f
private const val FRAME_INTERVAL_MS = 33L
private const val MAX_HEIGHT_SCALE_ATTEMPTS = 3
private const val DEFAULT_CONTENT_DESCRIPTION = "桌面歌词"

/** 颜色（ARGB int；0x8C/0xCC/0xFF 开头需显式截断为有符号 Int）。 */
private val PANEL_BACKGROUND_COLOR: Int = 0x66000000
private val CLOSE_GLYPH_COLOR: Int = 0xCCFFFFFF.toInt()
private val SHADOW_COLOR: Int = 0xCC000000.toInt()
private val DEFAULT_BASE_COLOR: Int = 0x8CFFFFFF.toInt()
private val DEFAULT_HIGHLIGHT_COLOR: Int = -1 // 0xFFFFFFFF

/**
 * android.util.Log 在 JVM 单测（android.jar stubs）里没有实现，直接调用会抛
 * "not mocked"；日志永远只是旁路，任何日志失败都不能影响悬浮窗流程。
 */
private fun lyricsLogInfo(message: String) {
    runCatching { Log.i(MUSIC_DESKTOP_LYRICS_LOG_TAG, message) }
}

private fun lyricsLogWarn(message: String, error: Throwable? = null) {
    runCatching {
        if (error != null) {
            Log.w(MUSIC_DESKTOP_LYRICS_LOG_TAG, message, error)
        } else {
            Log.w(MUSIC_DESKTOP_LYRICS_LOG_TAG, message)
        }
    }
}

/** 悬浮窗可用的屏幕安全矩形（px，right/bottom 为开区间，已扣除系统栏/刘海）。 */
internal data class OverlaySafeArea(
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
) {
    val width: Int get() = (right - left).coerceAtLeast(1)
    val height: Int get() = (bottom - top).coerceAtLeast(1)
}

private fun statusBarResourcePx(context: Context, name: String): Int {
    return try {
        val id = context.resources.getIdentifier(name, "dimen", "android")
        if (id > 0) context.resources.getDimensionPixelSize(id) else 0
    } catch (_: Throwable) {
        0
    }
}

/**
 * 计算安全区：API 30+ 使用 `maximumWindowMetrics` 全屏 bounds + systemBars/displayCutout
 * insets（overlay context 分屏/多窗口时取最大屏）；低版本或取 metrics 失败时回退
 * `displayMetrics` 扣除 status_bar/navigation_bar 资源高度。任何异常回退旧屏幕矩形。
 */
@Suppress("DEPRECATION")
private fun computeOverlaySafeArea(context: Context, windowManager: WindowManager?): OverlaySafeArea {
    var screenW = 1
    var screenH = 1
    return try {
        val dm = context.resources.displayMetrics
        screenW = dm.widthPixels.coerceAtLeast(1)
        screenH = dm.heightPixels.coerceAtLeast(1)
        var left = 0
        var top = 0
        var right = 0
        var bottom = 0
        var resolvedByMetrics = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && windowManager != null) {
            try {
                val metrics = windowManager.maximumWindowMetrics
                val bounds = metrics.bounds
                if (bounds.width() > 0 && bounds.height() > 0) {
                    screenW = bounds.width()
                    screenH = bounds.height()
                    val insets = metrics.windowInsets.getInsets(
                        WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
                    )
                    left = insets.left.coerceAtLeast(0)
                    top = insets.top.coerceAtLeast(0)
                    right = insets.right.coerceAtLeast(0)
                    bottom = insets.bottom.coerceAtLeast(0)
                    resolvedByMetrics = true
                }
            } catch (error: Throwable) {
                lyricsLogWarn("maximumWindowMetrics failed: ${error.javaClass.simpleName}", error)
            }
        }
        if (!resolvedByMetrics) {
            val topBar = statusBarResourcePx(context, "status_bar_height")
            val navBar = statusBarResourcePx(context, "navigation_bar_height")
            if (topBar > 0 && topBar < screenH / 3) top = topBar
            if (navBar > 0 && navBar < screenH / 3) bottom = navBar
        }
        val safeLeft = left.coerceIn(0, (screenW - 1).coerceAtLeast(0))
        val safeTop = top.coerceIn(0, (screenH - 1).coerceAtLeast(0))
        val safeRight = (screenW - right).coerceIn(safeLeft + 1, screenW)
        val safeBottom = (screenH - bottom).coerceIn(safeTop + 1, screenH)
        OverlaySafeArea(safeLeft, safeTop, safeRight, safeBottom)
    } catch (error: Throwable) {
        lyricsLogWarn("safe area failed: ${error.javaClass.simpleName}", error)
        OverlaySafeArea(0, 0, screenW.coerceAtLeast(1), screenH.coerceAtLeast(1))
    }
}

/** 把窗口坐标 clamp 回安全区（允许部分贴边但保留最小可见面积）。 */
internal fun clampOverlayPosition(
    safe: OverlaySafeArea,
    x: Int,
    y: Int,
    viewWidth: Int,
    viewHeight: Int,
): Pair<Int, Int> {
    val w = viewWidth.coerceAtLeast(1)
    val h = viewHeight.coerceAtLeast(1)
    val minX = safe.left
    val maxX = (safe.right - w).coerceAtLeast(minX)
    val minY = safe.top
    val maxY = (safe.bottom - h).coerceAtLeast(minY)
    return Pair(x.coerceIn(minX, maxX), y.coerceIn(minY, maxY))
}

/**
 * 位置预设锚定安全区：水平居中；top 距安全区顶约 8dp、bottom 距安全区底约
 * 12dp、center 在安全区内垂直居中；结果始终 clamp 在安全区内。
 */
internal fun computeAnchoredPosition(
    safe: OverlaySafeArea,
    density: Float,
    position: String,
    viewWidth: Int,
    viewHeight: Int,
): Pair<Int, Int> {
    val w = viewWidth.coerceAtLeast(1)
    val h = viewHeight.coerceAtLeast(1)
    val centerX = safe.left + (safe.width - w) / 2
    val topMargin = (POSITION_TOP_MARGIN_DP * density).roundToInt()
    val bottomMargin = (POSITION_BOTTOM_MARGIN_DP * density).roundToInt()
    val rawY = when (position) {
        POSITION_CENTER -> safe.top + (safe.height - h) / 2
        POSITION_BOTTOM -> safe.bottom - bottomMargin - h
        else -> safe.top + topMargin
    }
    return clampOverlayPosition(safe, centerX, rawY, w, h)
}

internal data class DesktopWord(
    val startMs: Long,
    val endMs: Long,
    val text: String,
)

internal data class DesktopLine(
    val timeMs: Long,
    val endMs: Long,
    val text: String,
    val words: List<DesktopWord>,
)

internal data class DesktopStyle(
    val baseColor: Int = DEFAULT_BASE_COLOR,
    val highlightColor: Int = DEFAULT_HIGHLIGHT_COLOR,
    val highlightEndColor: Int = DEFAULT_HIGHLIGHT_COLOR,
    val fontSize: Float = DEFAULT_FONT_SIZE,
    val karaokeGradient: Boolean = DEFAULT_KARAOKE_GRADIENT,
    val lineCount: Int = DEFAULT_LINE_COUNT,
    val position: String = DEFAULT_POSITION,
)

internal data class DesktopLyricsPayload(
    val lines: List<DesktopLine>,
    val positionMs: Long,
    val playing: Boolean,
    val fallbackTitle: String,
    val fallbackSubtitle: String,
    val style: DesktopStyle,
)

/**
 * 本地音乐「桌面歌词」原生桥：MethodChannel `fqapp/music_desktop_lyrics`
 * + EventChannel `fqapp/music_desktop_lyrics/events`。
 *
 * 使用 `WindowManager` + `TYPE_APPLICATION_OVERLAY`（API<26 用 TYPE_PHONE）
 * 自绘悬浮歌词 View，需要 `SYSTEM_ALERT_WINDOW`（由 Dart 侧先引导授权）。
 *
 * 方法：
 * - `isSupported` -> Boolean（minSdk 24 恒为 true）
 * - `hasPermission` -> Boolean（Settings.canDrawOverlays）
 * - `requestPermission` -> Boolean（拉起本应用的悬浮窗权限页）
 * - `show` (args payload) -> Boolean（无权限/创建失败返回 false）
 * - `update` ({positionMs, playing}) -> Boolean（未显示返回 false）
 * - `hide` -> Boolean（幂等，恒 true）
 * - `isShowing` -> Boolean
 *
 * 事件：
 * - `{type:"closed"}`（用户点击悬浮窗右上角 × 关闭时发送）
 *
 * 所有 WindowManager 操作都在主线程执行并包在 try/catch 中，只记日志不崩溃。
 */
internal class MusicDesktopLyricsPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private var appContext: Context? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private var windowManager: WindowManager? = null
    private var overlayView: OverlayLyricsView? = null
    private var overlayParams: WindowManager.LayoutParams? = null
    private var hasLastPosition: Boolean = false
    private var lastX: Int = 0
    private var lastY: Int = 0
    private var lastPanelWidth: Int = 0
    private var lastPanelHeight: Int = 0
    private var lastPosition: String? = null
    private var lastPositionWasUser: Boolean = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        try {
            appContext = binding.applicationContext
            try {
                methodChannel?.setMethodCallHandler(null)
            } catch (error: Throwable) {
                lyricsLogWarn("old method handler cleanup failed: ${error.javaClass.simpleName}", error)
            }
            try {
                eventChannel?.setStreamHandler(null)
            } catch (error: Throwable) {
                lyricsLogWarn("old stream handler cleanup failed: ${error.javaClass.simpleName}", error)
            }
            val method = MethodChannel(binding.binaryMessenger, MUSIC_DESKTOP_LYRICS_CHANNEL)
            method.setMethodCallHandler(this)
            methodChannel = method
            val events = EventChannel(binding.binaryMessenger, MUSIC_DESKTOP_LYRICS_EVENTS_CHANNEL)
            events.setStreamHandler(this)
            eventChannel = events
            lyricsLogInfo("attached")
        } catch (error: Throwable) {
            lyricsLogWarn("onAttachedToEngine failed: ${error.javaClass.simpleName}", error)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        try {
            eventSink = null
            try {
                methodChannel?.setMethodCallHandler(null)
            } catch (error: Throwable) {
                lyricsLogWarn("clear method handler failed: ${error.javaClass.simpleName}", error)
            }
            try {
                eventChannel?.setStreamHandler(null)
            } catch (error: Throwable) {
                lyricsLogWarn("clear stream handler failed: ${error.javaClass.simpleName}", error)
            }
            methodChannel = null
            eventChannel = null
            if (isMainThread()) {
                detachOverlayResources()
            } else {
                runOnMain { detachOverlayResources() }
            }
        } catch (error: Throwable) {
            lyricsLogWarn("onDetachedFromEngine failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun detachOverlayResources() {
        try {
            removeOverlayView()
        } catch (error: Throwable) {
            lyricsLogWarn("detach remove overlay failed: ${error.javaClass.simpleName}", error)
        }
        windowManager = null
        appContext = null
        lyricsLogInfo("engine detached")
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (!isMainThread()) {
            runOnMain { dispatchMethodCall(call, result) }
            return
        }
        dispatchMethodCall(call, result)
    }

    private fun dispatchMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val method = call.method
        try {
            when (method) {
                "isSupported" -> result.success(true)
                "hasPermission" -> result.success(hasOverlayPermission())
                "requestPermission" -> handleRequestPermission(result)
                "show" -> handleShow(call, result)
                "update" -> handleUpdate(call, result)
                "hide" -> handleHide(result)
                "isShowing" -> result.success(overlayView?.isAttachedToWindow == true)
                else -> result.notImplemented()
            }
        } catch (error: Throwable) {
            lyricsLogWarn("onMethodCall $method failed: ${error.javaClass.simpleName}", error)
            try {
                when (method) {
                    "show" -> result.error("OVERLAY_FAILED", error.message ?: "overlay failed", null)
                    "hide" -> result.success(true)
                    "isSupported", "hasPermission", "requestPermission", "isShowing", "update" ->
                        result.success(false)
                    else -> result.notImplemented()
                }
            } catch (replyError: Throwable) {
                lyricsLogWarn("error reply failed: ${replyError.javaClass.simpleName}", replyError)
            }
        }
    }

    private fun hasOverlayPermission(): Boolean {
        val context = appContext ?: return false
        return try {
            Settings.canDrawOverlays(context)
        } catch (error: Throwable) {
            lyricsLogWarn("canDrawOverlays failed: ${error.javaClass.simpleName}", error)
            false
        }
    }

    private fun handleRequestPermission(result: MethodChannel.Result) {
        val context = appContext
        if (context == null) {
            lyricsLogWarn("requestPermission skipped: no application context")
            result.success(false)
            return
        }
        if (hasOverlayPermission()) {
            lyricsLogInfo("requestPermission already granted")
            result.success(true)
            return
        }
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:${context.packageName}"),
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            lyricsLogInfo("requestPermission opened settings")
            result.success(true)
        } catch (error: Throwable) {
            lyricsLogWarn("requestPermission failed: ${error.javaClass.simpleName}", error)
            result.success(false)
        }
    }

    private fun handleShow(call: MethodCall, result: MethodChannel.Result) {
        if (!hasOverlayPermission()) {
            lyricsLogWarn("show rejected: overlay permission not granted")
            // 权限被收回时清掉可能残留的旧悬浮窗，避免无权窗口继续挂在屏幕上。
            try {
                removeOverlayView()
            } catch (error: Throwable) {
                lyricsLogWarn("cleanup on denied show failed: ${error.javaClass.simpleName}", error)
            }
            result.success(false)
            return
        }
        val args = call.arguments as? Map<*, *>
        if (args == null) {
            lyricsLogWarn("show rejected: arguments are not a map")
            result.error("OVERLAY_FAILED", "invalid show arguments", null)
            return
        }
        val payload = try {
            parseDesktopLyricsPayload(args)
        } catch (error: Throwable) {
            lyricsLogWarn("show parse failed: ${error.javaClass.simpleName}", error)
            result.error("OVERLAY_FAILED", error.message ?: "invalid payload", null)
            return
        }
        try {
            val existingAttached = overlayView?.takeIf { it.isAttachedToWindow }
            val view = ensureOverlay(payload)
            if (view == null) {
                lyricsLogWarn("show failed: overlay view unavailable")
                result.success(false)
                return
            }
            if (view === existingAttached) {
                // 复用已挂载 view：更新负载；位置预设变化时由 view 重新锚定。
                view.updatePayload(payload)
            }
            lastPosition = payload.style.position
            view.updateClock(payload.positionMs, payload.playing)
            lyricsLogInfo(
                "show ok lines=${payload.lines.size} positionMs=${payload.positionMs} " +
                    "playing=${payload.playing} gradient=${payload.style.karaokeGradient} " +
                    "fontSize=${payload.style.fontSize} lineCount=${payload.style.lineCount} " +
                    "position=${payload.style.position}",
            )
            result.success(true)
        } catch (error: Throwable) {
            lyricsLogWarn("show failed: ${error.javaClass.simpleName}", error)
            result.error("OVERLAY_FAILED", error.message ?: "show failed", null)
        }
    }

    private fun handleUpdate(call: MethodCall, result: MethodChannel.Result) {
        val view = overlayView
        if (view == null || !view.isAttachedToWindow) {
            result.success(false)
            return
        }
        val args = call.arguments as? Map<*, *>
        val positionMs = (args?.get("positionMs") as? Number)?.toLong() ?: 0L
        val playing = (args?.get("playing") as? Boolean) ?: false
        view.updateClock(positionMs, playing)
        view.invalidate()
        result.success(true)
    }

    private fun handleHide(result: MethodChannel.Result) {
        val removed = removeOverlayView()
        lyricsLogInfo("hide removed=$removed")
        result.success(true)
    }

    private fun ensureOverlay(payload: DesktopLyricsPayload): OverlayLyricsView? {
        val existing = overlayView
        if (existing != null) {
            if (existing.isAttachedToWindow) return existing
            // 旧 view 已从窗口分离（异常/OEM 回收）：释放后重建，避免向失效 view 定向。
            lyricsLogWarn("stale detached overlay view; recreating")
            removeOverlayView()
        }
        val context = appContext ?: return null
        val wm = obtainWindowManager() ?: return null
        val view = OverlayLyricsView(
            context = context,
            onClose = { handleNativeClose() },
            onMoved = { x, y ->
                lastX = x
                lastY = y
                hasLastPosition = true
            },
        )
        val position = payload.style.position
        // 同一位置预设且上次由用户拖动 → 保留拖动坐标；否则按预设锚定。
        val reuseUserPosition = hasLastPosition &&
            lastPosition == position &&
            lastPositionWasUser
        val params = createLayoutParams()
        val safe = computeOverlaySafeArea(context, wm)
        val density = context.resources.displayMetrics.density
        val fallbackSize = dpToPx(context, MIN_VISIBLE_DP)
        val estWidth = if (lastPanelWidth > 0) lastPanelWidth else fallbackSize
        val estHeight = if (lastPanelHeight > 0) lastPanelHeight else fallbackSize
        val initial = if (reuseUserPosition) {
            clampOverlayPosition(safe, lastX, lastY, estWidth, estHeight)
        } else {
            computeAnchoredPosition(safe, density, position, estWidth, estHeight)
        }
        params.x = initial.first
        params.y = initial.second
        view.bindWindow(wm, params, position, anchor = !reuseUserPosition)
        view.updatePayload(payload)
        // 预测量前先应用播放进度，确保按当前活动行而不是第 0 行计算面板尺寸。
        view.updateClock(payload.positionMs, payload.playing)
        if (!reuseUserPosition) {
            // 加入窗口前先测量真实面板尺寸，再按位置预设精确锚定（避免首帧跳动）。
            try {
                val unrestricted = View.MeasureSpec.makeMeasureSpec(
                    0,
                    View.MeasureSpec.UNSPECIFIED,
                )
                view.measure(unrestricted, unrestricted)
                val measuredW = view.measuredWidth.coerceAtLeast(1)
                val measuredH = view.measuredHeight.coerceAtLeast(1)
                val anchored = computeAnchoredPosition(safe, density, position, measuredW, measuredH)
                params.x = anchored.first
                params.y = anchored.second
            } catch (error: Throwable) {
                lyricsLogWarn("pre-measure failed: ${error.javaClass.simpleName}", error)
            }
        }
        return try {
            wm.addView(view, params)
            overlayView = view
            overlayParams = params
            lastX = params.x
            lastY = params.y
            hasLastPosition = true
            lastPosition = position
            lastPositionWasUser = reuseUserPosition
            lyricsLogInfo(
                "overlay added x=${params.x} y=${params.y} position=$position " +
                    "anchor=${!reuseUserPosition}",
            )
            view
        } catch (error: Throwable) {
            // BadTokenException / 厂商拒绝 / 权限被回收等：只记日志并降级失败。
            lyricsLogWarn("addView failed: ${error.javaClass.simpleName}", error)
            try {
                view.releaseOverlay()
            } catch (releaseError: Throwable) {
                lyricsLogWarn("release failed view failed: ${releaseError.javaClass.simpleName}", releaseError)
            }
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun createLayoutParams(): WindowManager.LayoutParams {
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            WindowManager.LayoutParams.TYPE_PHONE
        }
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        )
        params.gravity = Gravity.TOP or Gravity.START
        return params
    }

    private fun obtainWindowManager(): WindowManager? {
        windowManager?.let { return it }
        val context = appContext ?: return null
        return try {
            (context.getSystemService(Context.WINDOW_SERVICE) as? WindowManager)?.also {
                windowManager = it
            }
        } catch (error: Throwable) {
            lyricsLogWarn("window manager unavailable: ${error.javaClass.simpleName}", error)
            null
        }
    }

    /** 移除悬浮窗（幂等），保存最后位置/尺寸供下次显示复用。 */
    private fun removeOverlayView(): Boolean {
        val view = overlayView ?: return false
        val params = overlayParams
        if (params != null) {
            lastX = params.x
            lastY = params.y
            hasLastPosition = true
        }
        if (view.width > 0) lastPanelWidth = view.width
        if (view.height > 0) lastPanelHeight = view.height
        lastPositionWasUser = view.isUserPositioned()
        overlayView = null
        overlayParams = null
        try {
            view.releaseOverlay()
        } catch (error: Throwable) {
            lyricsLogWarn("release overlay failed: ${error.javaClass.simpleName}", error)
        }
        val wm = windowManager ?: try {
            obtainWindowManager()
        } catch (_: Throwable) {
            null
        }
        if (wm != null) {
            try {
                wm.removeView(view)
            } catch (error: Throwable) {
                lyricsLogWarn("removeView failed: ${error.javaClass.simpleName}", error)
            }
        } else {
            lyricsLogWarn("removeView skipped: no window manager")
        }
        return true
    }

    /** 用户点击悬浮窗 ×：先移除 view，再通知 Dart `{type:"closed"}`。 */
    private fun handleNativeClose() {
        try {
            removeOverlayView()
            notifyClosed()
            lyricsLogInfo("native close")
        } catch (error: Throwable) {
            lyricsLogWarn("native close failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun notifyClosed() {
        val sink = eventSink ?: return
        val payload: Map<String, Any> = mapOf("type" to "closed")
        val send = {
            try {
                sink.success(payload)
            } catch (error: Throwable) {
                lyricsLogWarn("closed event failed: ${error.javaClass.simpleName}", error)
            }
        }
        if (isMainThread()) {
            send()
        } else {
            runOnMain(send)
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        try {
            eventSink = events
            lyricsLogInfo("events listen")
        } catch (error: Throwable) {
            lyricsLogWarn("onListen failed: ${error.javaClass.simpleName}", error)
        }
    }

    override fun onCancel(arguments: Any?) {
        try {
            eventSink = null
            lyricsLogInfo("events cancel")
        } catch (error: Throwable) {
            lyricsLogWarn("onCancel failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun isMainThread(): Boolean {
        return try {
            Looper.myLooper() == Looper.getMainLooper()
        } catch (_: Throwable) {
            false
        }
    }

    private fun runOnMain(block: () -> Unit) {
        try {
            Handler(Looper.getMainLooper()).post {
                try {
                    block()
                } catch (error: Throwable) {
                    lyricsLogWarn("main task failed: ${error.javaClass.simpleName}", error)
                }
            }
        } catch (error: Throwable) {
            lyricsLogWarn("post to main failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun dpToPx(context: Context, value: Float): Int {
        return try {
            (value * context.resources.displayMetrics.density).roundToInt()
        } catch (_: Throwable) {
            value.toInt()
        }
    }
}

/** 容错解析 `show` 参数；任何字段缺失/类型错误都走默认值或跳过该条目。 */
private fun parseDesktopLyricsPayload(args: Map<*, *>): DesktopLyricsPayload {
    val lines = ArrayList<DesktopLine>()
    val rawLines = args["lines"] as? List<*>
    if (rawLines != null) {
        for (rawLine in rawLines) {
            val lineMap = rawLine as? Map<*, *> ?: continue
            val timeMs = (lineMap["timeMs"] as? Number)?.toLong() ?: 0L
            val endMs = (lineMap["endMs"] as? Number)?.toLong() ?: timeMs
            val words = ArrayList<DesktopWord>()
            val rawWords = lineMap["words"] as? List<*>
            if (rawWords != null) {
                for (rawWord in rawWords) {
                    val wordMap = rawWord as? Map<*, *> ?: continue
                    val wordText = (wordMap["text"] as? String) ?: continue
                    if (wordText.isEmpty()) continue
                    val startMs = (wordMap["startMs"] as? Number)?.toLong() ?: 0L
                    val wordEndMs = (wordMap["endMs"] as? Number)?.toLong() ?: startMs
                    words.add(DesktopWord(startMs, wordEndMs, wordText))
                }
            }
            var text = (lineMap["text"] as? String) ?: ""
            if (text.isEmpty() && words.isNotEmpty()) {
                text = words.joinToString("") { it.text }
            }
            if (text.isBlank()) continue
            lines.add(
                DesktopLine(
                    timeMs = timeMs,
                    endMs = maxOf(endMs, timeMs),
                    text = text,
                    words = if (words.isEmpty()) emptyList() else words,
                ),
            )
        }
    }
    lines.sortBy { it.timeMs }
    val styleMap = args["style"] as? Map<*, *>
    val rawFontSize = (styleMap?.get("fontSize") as? Number)?.toFloat() ?: DEFAULT_FONT_SIZE
    val fontSize = if (rawFontSize.isFinite() && rawFontSize > 0f) {
        rawFontSize.coerceIn(MIN_FONT_SP, MAX_FONT_SP)
    } else {
        DEFAULT_FONT_SIZE
    }
    val highlightColor = (styleMap?.get("highlightColor") as? Number)?.toInt()
        ?: DEFAULT_HIGHLIGHT_COLOR
    val highlightEndColor = (styleMap?.get("highlightEndColor") as? Number)?.toInt()
        ?: highlightColor
    val rawLineCount = styleMap?.get("lineCount") as? Number
    val lineCount = if (rawLineCount != null && rawLineCount.toDouble().isFinite()) {
        rawLineCount.toInt().coerceIn(MIN_LINE_COUNT, MAX_LINE_COUNT)
    } else {
        DEFAULT_LINE_COUNT
    }
    val rawPosition = (styleMap?.get("position") as? String)?.trim()?.lowercase()
    val position = when (rawPosition) {
        POSITION_TOP -> POSITION_TOP
        POSITION_CENTER -> POSITION_CENTER
        POSITION_BOTTOM -> POSITION_BOTTOM
        else -> DEFAULT_POSITION
    }
    val style = DesktopStyle(
        baseColor = (styleMap?.get("baseColor") as? Number)?.toInt() ?: DEFAULT_BASE_COLOR,
        highlightColor = highlightColor,
        highlightEndColor = highlightEndColor,
        fontSize = fontSize,
        karaokeGradient = (styleMap?.get("karaokeGradient") as? Boolean)
            ?: DEFAULT_KARAOKE_GRADIENT,
        lineCount = lineCount,
        position = position,
    )
    return DesktopLyricsPayload(
        lines = lines,
        positionMs = ((args["positionMs"] as? Number)?.toLong() ?: 0L).coerceAtLeast(0L),
        playing = (args["playing"] as? Boolean) ?: false,
        fallbackTitle = (args["fallbackTitle"] as? String) ?: "",
        fallbackSubtitle = (args["fallbackSubtitle"] as? String) ?: "",
        style = style,
    )
}

internal enum class RowRole { FALLBACK_TITLE, FALLBACK_SUBTITLE, CURRENT, NEXT }

internal class WordSpan(
    val text: String,
    val startMs: Long,
    val endMs: Long,
    val x: Float,
    val width: Float,
)

internal class RowPlan(
    val text: String,
    val fontPx: Float,
    val bold: Boolean,
    val widthPx: Float,
    val ascent: Float,
    val descent: Float,
    val role: RowRole,
    val words: List<WordSpan>,
    val lineStartMs: Long,
    val lineEndMs: Long,
)

internal class OverlayPlan(
    val rows: List<RowPlan>,
    val panelWidth: Int,
    val panelHeight: Int,
)

internal class RawRow(
    val text: String,
    val baseFontPx: Float,
    val minFontPx: Float,
    val bold: Boolean,
    val role: RowRole,
    val words: List<DesktopWord>,
    val lineStartMs: Long,
    val lineEndMs: Long,
)

/**
 * 自绘桌面歌词悬浮 View：半透明圆角深色面板 + 当前行大字（逐词/整行卡拉 OK
 * 填充）+ 下一行小字；右侧保留独立关闭列（× 热区不覆盖歌词文本），支持拖动
 * （clamp 到安全区）。排版结果按 payload 版本/活动行/安全区/密度缓存，播放中
 * 约 30fps 重绘并仅按 uptimeMillis 更新进度；暂停时静止。
 */
internal class OverlayLyricsView(
    context: Context,
    private val onClose: () -> Unit,
    private val onMoved: (Int, Int) -> Unit,
) : View(context) {

    private var payload: DesktopLyricsPayload? = null
    private var payloadVersion: Int = 0
    private var basePositionMs: Long = 0L
    private var baseUptimeMs: Long = SystemClock.uptimeMillis()
    private var playing: Boolean = false
    private var released: Boolean = false

    private var windowManagerRef: WindowManager? = null
    private var layoutParamsRef: WindowManager.LayoutParams? = null
    private var currentPosition: String = DEFAULT_POSITION
    private var userPositioned: Boolean = false

    private var cachedSafeArea: OverlaySafeArea? = null
    private var cachedPlan: OverlayPlan? = null
    private var cachedPlanKey: OverlayPlanKey? = null

    private data class OverlayPlanKey(
        val payloadVersion: Int,
        val activeLineIndex: Int,
        val safeWidth: Int,
        val safeHeight: Int,
        val densityKey: Int,
    )

    private val frameRunnable = Runnable {
        if (!released && playing && isAttachedToWindow) {
            invalidate()
        }
    }

    private val touchSlop: Int = ViewConfiguration.get(context).scaledTouchSlop
    private var downRawX: Float = 0f
    private var downRawY: Float = 0f
    private var downWindowX: Int = 0
    private var downWindowY: Int = 0
    private var downOnClose: Boolean = false
    private var dragging: Boolean = false

    private val panelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = PANEL_BACKGROUND_COLOR
        style = Paint.Style.FILL
    }
    private val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val measurePaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val closePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = CLOSE_GLYPH_COLOR
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }
    private val panelRect = RectF()

    fun bindWindow(
        windowManager: WindowManager,
        params: WindowManager.LayoutParams,
        position: String = DEFAULT_POSITION,
        anchor: Boolean = true,
    ) {
        windowManagerRef = windowManager
        layoutParamsRef = params
        currentPosition = position
        userPositioned = !anchor
        cachedSafeArea = null
        cachedPlan = null
        cachedPlanKey = null
    }

    /** 当前位置是否由用户拖动决定（false = 仍按位置预设锚定）。 */
    fun isUserPositioned(): Boolean = userPositioned

    fun updatePayload(newPayload: DesktopLyricsPayload) {
        if (released) return
        val positionChanged = newPayload.style.position != currentPosition
        payload = newPayload
        payloadVersion += 1
        cachedPlan = null
        cachedPlanKey = null
        if (positionChanged) {
            // 位置预设切换：重新锚定并清除拖动状态（之后再次拖动仍生效）。
            currentPosition = newPayload.style.position
            userPositioned = false
            if (isAttachedToWindow) {
                anchorParams()
            }
        }
        requestLayout()
        invalidate()
    }

    fun updateClock(positionMs: Long, playing: Boolean) {
        if (released) return
        basePositionMs = positionMs.coerceAtLeast(0L)
        baseUptimeMs = SystemClock.uptimeMillis()
        this.playing = playing
        if (!playing) {
            try {
                removeCallbacks(frameRunnable)
            } catch (_: Throwable) {
                // 帧回调清理失败仅忽略。
            }
        }
        if (isAttachedToWindow) {
            invalidate()
        }
    }

    /** 插件移除 view 前调用：停止逐帧重绘并释放负载引用。 */
    fun releaseOverlay() {
        released = true
        playing = false
        payload = null
        payloadVersion += 1
        cachedPlan = null
        cachedPlanKey = null
        cachedSafeArea = null
        windowManagerRef = null
        layoutParamsRef = null
        userPositioned = false
        currentPosition = DEFAULT_POSITION
        try {
            removeCallbacks(frameRunnable)
        } catch (_: Throwable) {
            // 帧回调清理失败仅忽略。
        }
    }

    private fun nowPositionMs(): Long {
        if (!playing) return basePositionMs
        val elapsed = SystemClock.uptimeMillis() - baseUptimeMs
        return if (elapsed > 0L) basePositionMs + elapsed else basePositionMs
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        cachedSafeArea = null
        if (!released) {
            invalidate()
        }
        post { settlePosition() }
    }

    override fun onDetachedFromWindow() {
        try {
            removeCallbacks(frameRunnable)
        } catch (_: Throwable) {
            // 帧回调清理失败仅忽略。
        }
        super.onDetachedFromWindow()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        post { settlePosition() }
    }

    override fun onConfigurationChanged(newConfig: Configuration?) {
        super.onConfigurationChanged(newConfig)
        cachedSafeArea = null
        cachedPlan = null
        cachedPlanKey = null
        requestLayout()
        post { settlePosition() }
    }

    /** 未拖动时按预设锚定（面板尺寸/旋转/切位置后）；已拖动时只 clamp 回安全区。 */
    private fun settlePosition() {
        try {
            if (released || !isAttachedToWindow) return
            if (!userPositioned) {
                anchorParams()
            } else {
                clampPositionAndUpdate()
            }
        } catch (error: Throwable) {
            lyricsLogWarn("settlePosition failed: ${error.javaClass.simpleName}", error)
        }
    }

    /** 按 [currentPosition] 预设把窗口锚定到安全区（水平居中）；返回是否已定位。 */
    private fun anchorParams(): Boolean {
        val wm = windowManagerRef ?: return false
        val lp = layoutParamsRef ?: return false
        val viewW = when {
            width > 0 -> width
            measuredWidth > 0 -> measuredWidth
            else -> return false
        }
        val viewH = when {
            height > 0 -> height
            measuredHeight > 0 -> measuredHeight
            else -> return false
        }
        val safe = currentSafeArea()
        val density = resources.displayMetrics.density
        val target = computeAnchoredPosition(safe, density, currentPosition, viewW, viewH)
        if (lp.x == target.first && lp.y == target.second) return true
        lp.x = target.first
        lp.y = target.second
        try {
            wm.updateViewLayout(this, lp)
            onMoved(lp.x, lp.y)
        } catch (error: Throwable) {
            lyricsLogWarn("anchor updateViewLayout failed: ${error.javaClass.simpleName}", error)
            return false
        }
        return true
    }

    private fun currentSafeArea(): OverlaySafeArea {
        cachedSafeArea?.let { return it }
        val computed = computeOverlaySafeArea(context, windowManagerRef)
        cachedSafeArea = computed
        return computed
    }

    /** 旋转/尺寸变化后把窗口重新 clamp 回安全区（主线程）；整体 try/catch 不崩。 */
    private fun clampPositionAndUpdate() {
        try {
            if (released || !isAttachedToWindow) return
            val wm = windowManagerRef ?: return
            val lp = layoutParamsRef ?: return
            val changed = clampParams(lp)
            if (changed) {
                wm.updateViewLayout(this, lp)
                onMoved(lp.x, lp.y)
            }
            invalidate()
        } catch (error: Throwable) {
            lyricsLogWarn("clampPositionAndUpdate failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun clampParams(lp: WindowManager.LayoutParams): Boolean {
        val safe = currentSafeArea()
        val minVisible = dp(MIN_VISIBLE_DP).toInt()
        val viewW = when {
            width > 0 -> width
            measuredWidth > 0 -> measuredWidth
            else -> minVisible
        }
        val viewH = when {
            height > 0 -> height
            measuredHeight > 0 -> measuredHeight
            else -> minVisible
        }
        val minX = safe.left
        val maxX = (safe.right - viewW).coerceAtLeast(minX)
        val minY = safe.top
        val maxY = (safe.bottom - viewH).coerceAtLeast(minY)
        val clampedX = lp.x.coerceIn(minX, maxX)
        val clampedY = lp.y.coerceIn(minY, maxY)
        if (clampedX != lp.x || clampedY != lp.y) {
            lp.x = clampedX
            lp.y = clampedY
            return true
        }
        return false
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        try {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downRawX = event.rawX
                    downRawY = event.rawY
                    val lp = layoutParamsRef
                    downWindowX = lp?.x ?: 0
                    downWindowY = lp?.y ?: 0
                    downOnClose = isInCloseHotspot(event.x, event.y)
                    dragging = false
                    return true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - downRawX
                    val dy = event.rawY - downRawY
                    if (!dragging && (dx * dx + dy * dy) > (touchSlop * touchSlop)) {
                        dragging = true
                        userPositioned = true
                        downOnClose = false
                    }
                    if (dragging) {
                        val wm = windowManagerRef
                        val lp = layoutParamsRef
                        if (wm != null && lp != null) {
                            lp.x = downWindowX + dx.roundToInt()
                            lp.y = downWindowY + dy.roundToInt()
                            clampParams(lp)
                            try {
                                wm.updateViewLayout(this, lp)
                                onMoved(lp.x, lp.y)
                            } catch (error: Throwable) {
                                lyricsLogWarn(
                                    "updateViewLayout(drag) failed: ${error.javaClass.simpleName}",
                                    error,
                                )
                            }
                        }
                    }
                    return true
                }
                MotionEvent.ACTION_UP -> {
                    val wasDragging = dragging
                    val shouldClose = !dragging && downOnClose
                    dragging = false
                    downOnClose = false
                    if (shouldClose) {
                        onClose()
                    } else if (!wasDragging) {
                        performClick()
                    }
                    return true
                }
                MotionEvent.ACTION_CANCEL -> {
                    dragging = false
                    downOnClose = false
                    return true
                }
                else -> return super.onTouchEvent(event)
            }
        } catch (error: Throwable) {
            lyricsLogWarn("onTouchEvent failed: ${error.javaClass.simpleName}", error)
            return true
        }
    }

    override fun performClick(): Boolean {
        return super.performClick()
    }

    private fun isInCloseHotspot(x: Float, y: Float): Boolean {
        if (width <= 0) return false
        val reserve = dp(CLOSE_RESERVE_DP)
        val left = width.toFloat() - reserve
        val hotspotHeight = minOf(height.toFloat(), dp(CLOSE_HOTSPOT_DP))
        // 仅覆盖独立关闭列（行文本内容区止于 width - reserve），不与歌词文本重叠。
        return x >= left && x <= width.toFloat() && y >= 0f && y <= hotspotHeight
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val plan = try {
            resolvePlan(nowPositionMs(), resources.displayMetrics.density)
        } catch (error: Throwable) {
            lyricsLogWarn("onMeasure plan failed: ${error.javaClass.simpleName}", error)
            null
        }
        if (plan == null) {
            setMeasuredDimension(maxOf(1, dp(120f).toInt()), maxOf(1, dp(48f).toInt()))
            return
        }
        setMeasuredDimension(plan.panelWidth.coerceAtLeast(1), plan.panelHeight.coerceAtLeast(1))
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (released) return
        try {
            drawOverlay(canvas)
        } catch (error: Throwable) {
            lyricsLogWarn("onDraw failed: ${error.javaClass.simpleName}", error)
        }
        if (!released && playing && isAttachedToWindow) {
            // 限帧约 30fps；位置推进仍在每帧按 uptimeMillis 精确插值。
            removeCallbacks(frameRunnable)
            postDelayed(frameRunnable, FRAME_INTERVAL_MS)
        }
    }

    private fun drawOverlay(canvas: Canvas) {
        val viewW = width.toFloat()
        val viewH = height.toFloat()
        if (viewW <= 0f || viewH <= 0f) return
        val density = resources.displayMetrics.density
        val positionMs = nowPositionMs()
        val plan = resolvePlan(positionMs, density)
        if (plan.panelWidth != width || plan.panelHeight != height) {
            // 活动行/文案变化后重新布局以适配面板尺寸（下一帧生效）。
            requestLayout()
        }
        updateAccessibilityDescription(plan)
        panelRect.set(0f, 0f, viewW, viewH)
        val corner = dp(CORNER_RADIUS_DP)
        canvas.drawRoundRect(panelRect, corner, corner, panelPaint)

        val paddingH = PADDING_H_DP * density
        val closeReserve = CLOSE_RESERVE_DP * density
        val contentWidth = (viewW - paddingH - closeReserve).coerceAtLeast(1f)
        // 仅在左侧内容区绘制文字，保证任何时刻（含换行后一帧旧尺寸）文本都不进入关闭列。
        canvas.save()
        try {
            canvas.clipRect(paddingH, 0f, (viewW - closeReserve).coerceAtLeast(paddingH + 1f), viewH)
            var y = PADDING_V_DP * density
            val gap = ROW_GAP_DP * density
            for (row in plan.rows) {
                val rowHeight = row.descent - row.ascent
                val left = paddingH + (contentWidth - row.widthPx) * 0.5f
                val baseline = y - row.ascent
                if (row.role == RowRole.CURRENT) {
                    drawCurrentRow(canvas, row, left, baseline, y, y + rowHeight, positionMs)
                } else {
                    drawPlainRow(canvas, row, left, baseline)
                }
                y += rowHeight + gap
            }
        } finally {
            canvas.restore()
        }
        drawCloseGlyph(canvas, viewW, viewH)
    }

    private fun updateAccessibilityDescription(plan: OverlayPlan) {
        val text = plan.rows.firstOrNull {
            it.role == RowRole.CURRENT || it.role == RowRole.FALLBACK_TITLE
        }?.text?.takeIf { it.isNotBlank() } ?: DEFAULT_CONTENT_DESCRIPTION
        try {
            if (contentDescription?.toString() != text) {
                contentDescription = text
            }
        } catch (_: Throwable) {
            // 无障碍属性仅尽力而为。
        }
    }

    private fun drawPlainRow(canvas: Canvas, row: RowPlan, left: Float, baseline: Float) {
        val style = payload?.style
        textPaint.textSize = row.fontPx
        textPaint.typeface = if (row.bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        // 非当前行始终纯色绘制：清除上一行可能残留的高亮渐变 shader。
        textPaint.shader = null
        textPaint.color = if (row.role == RowRole.FALLBACK_TITLE) {
            style?.highlightColor ?: DEFAULT_HIGHLIGHT_COLOR
        } else {
            style?.baseColor ?: DEFAULT_BASE_COLOR
        }
        applyTextShadow(textPaint)
        canvas.drawText(row.text, left, baseline, textPaint)
    }

    private fun drawCurrentRow(
        canvas: Canvas,
        row: RowPlan,
        left: Float,
        baseline: Float,
        rowTop: Float,
        rowBottom: Float,
        positionMs: Long,
    ) {
        val style = payload?.style
        val baseColor = style?.baseColor ?: DEFAULT_BASE_COLOR
        val highlightColor = style?.highlightColor ?: DEFAULT_HIGHLIGHT_COLOR
        val highlightEndColor = style?.highlightEndColor ?: highlightColor
        val karaokeGradient = style?.karaokeGradient ?: DEFAULT_KARAOKE_GRADIENT
        textPaint.textSize = row.fontPx
        textPaint.typeface = Typeface.DEFAULT_BOLD
        applyTextShadow(textPaint)
        if (!karaokeGradient) {
            // karaokeGradient=false：整行直接用高亮纯色，不做填充裁剪/渐变。
            textPaint.shader = null
            textPaint.color = highlightColor
            canvas.drawText(row.text, left, baseline, textPaint)
            return
        }
        // 基础未唱层：纯 baseColor。
        textPaint.shader = null
        textPaint.color = baseColor
        if (row.words.isNotEmpty()) {
            // 基础层同样按 WordSpan.x 逐词绘制，避免跨词 kerning 与高亮层错位。
            for (word in row.words) {
                if (word.width <= 0f) continue
                canvas.drawText(word.text, left + word.x, baseline, textPaint)
            }
        } else {
            canvas.drawText(row.text, left, baseline, textPaint)
        }
        val shadowPad = 6f * resources.displayMetrics.density
        val clipTop = rowTop - shadowPad
        val clipBottom = rowBottom + shadowPad
        // 已唱高亮层：高亮色 == 结束色用纯色；否则整行范围（left..left+width）
        // 从左到右 LinearGradient，逐词/整行裁剪后共享同一行坐标渐变。
        textPaint.color = highlightColor
        textPaint.shader = if (highlightEndColor != highlightColor && row.widthPx > 0f) {
            LinearGradient(
                left,
                0f,
                left + row.widthPx,
                0f,
                highlightColor,
                highlightEndColor,
                Shader.TileMode.CLAMP,
            )
        } else {
            null
        }
        if (row.words.isNotEmpty()) {
            for (word in row.words) {
                val progress = progressBetween(positionMs, word.startMs, word.endMs)
                if (progress <= 0f || word.width <= 0f) continue
                val wordLeft = left + word.x
                val clipRight = wordLeft + word.width * progress
                canvas.save()
                try {
                    canvas.clipRect(wordLeft, clipTop, clipRight, clipBottom)
                    canvas.drawText(word.text, wordLeft, baseline, textPaint)
                } finally {
                    canvas.restore()
                }
            }
        } else {
            val progress = progressBetween(positionMs, row.lineStartMs, row.lineEndMs)
            if (progress > 0f && row.widthPx > 0f) {
                canvas.save()
                try {
                    canvas.clipRect(left, clipTop, left + row.widthPx * progress, clipBottom)
                    canvas.drawText(row.text, left, baseline, textPaint)
                } finally {
                    canvas.restore()
                }
            }
        }
        textPaint.shader = null
    }

    private fun drawCloseGlyph(canvas: Canvas, viewW: Float, viewH: Float) {
        if (viewW <= 0f || viewH <= 0f) return
        val reserve = dp(CLOSE_RESERVE_DP)
        val hotspotHeight = minOf(viewH, dp(CLOSE_HOTSPOT_DP))
        val cx = viewW - reserve * 0.5f
        val cy = hotspotHeight * 0.5f
        val arm = dp(4.5f)
        closePaint.strokeWidth = dp(1.6f)
        canvas.drawLine(cx - arm, cy - arm, cx + arm, cy + arm, closePaint)
        canvas.drawLine(cx + arm, cy - arm, cx - arm, cy + arm, closePaint)
    }

    private fun applyTextShadow(paint: TextPaint) {
        val density = resources.displayMetrics.density
        paint.setShadowLayer(3f * density, 0f, 1f * density, SHADOW_COLOR)
    }

    private fun dp(value: Float): Float = value * resources.displayMetrics.density

    private fun progressBetween(positionMs: Long, startMs: Long, endMs: Long): Float {
        if (endMs <= startMs) {
            return if (positionMs >= startMs) 1f else 0f
        }
        val value = (positionMs - startMs).toDouble() / (endMs - startMs).toDouble()
        return value.coerceIn(0.0, 1.0).toFloat()
    }

    private fun maxPanelWidthPx(safeArea: OverlaySafeArea): Float {
        val density = resources.displayMetrics.density
        val safeW = safeArea.width.toFloat()
        return (safeW - PANEL_MARGIN_DP * density).coerceIn(1f, safeW)
    }

    private fun findActiveLineIndex(lines: List<DesktopLine>, positionMs: Long): Int {
        if (lines.isEmpty()) return -1
        var index = 0
        for (i in lines.indices) {
            if (lines[i].timeMs <= positionMs) {
                index = i
            } else {
                break
            }
        }
        return index
    }

    private fun resolveActiveLineIndex(positionMs: Long): Int {
        val lines = payload?.lines ?: return -1
        return findActiveLineIndex(lines, positionMs)
    }

    /** 缓存排版结果：仅 payload 版本 / 活动行 / 安全区 / 密度变化时才重新 measureText。 */
    private fun resolvePlan(positionMs: Long, density: Float): OverlayPlan {
        val safe = currentSafeArea()
        val activeIndex = resolveActiveLineIndex(positionMs)
        val key = OverlayPlanKey(
            payloadVersion = payloadVersion,
            activeLineIndex = activeIndex,
            safeWidth = safe.width,
            safeHeight = safe.height,
            densityKey = (density * 1000f).roundToInt(),
        )
        val cached = cachedPlan
        if (cached != null && cachedPlanKey == key) return cached
        val plan = buildPlan(density, safe, activeIndex)
        cachedPlan = plan
        cachedPlanKey = key
        return plan
    }

    private fun buildPlan(
        density: Float,
        safeArea: OverlaySafeArea,
        activeIndex: Int,
    ): OverlayPlan {
        val current = payload
        val maxPanelWidth = maxPanelWidthPx(safeArea)
        val paddingH = PADDING_H_DP * density
        val paddingV = PADDING_V_DP * density
        val closeReserve = CLOSE_RESERVE_DP * density
        val rowGap = ROW_GAP_DP * density
        val maxTextWidth = (maxPanelWidth - paddingH - closeReserve).coerceAtLeast(1f)
        val styleFontSize = (payload?.style?.fontSize ?: DEFAULT_FONT_SIZE)
            .coerceIn(MIN_FONT_SP, MAX_FONT_SP)
        val baseFontSp = styleFontSize.coerceAtLeast(MIN_FONT_SP)
        val baseCurrentPx = baseFontSp * density
        val widthFloorPx = minOf(MIN_CURRENT_FONT_SP * density, baseCurrentPx)
        val lines = current?.lines ?: emptyList()
        val lineCount = (current?.style?.lineCount ?: DEFAULT_LINE_COUNT)
            .coerceIn(MIN_LINE_COUNT, MAX_LINE_COUNT)

        // 后续行字号 = 当前行实际字号（含自动缩小后）× 0.68（第二行）/ 0.58（第三行）。
        fun buildRows(fontScale: Float): List<RowPlan> {
            val scaledBasePx = baseCurrentPx * fontScale
            val scaledFloorPx = minOf(widthFloorPx, scaledBasePx)
            val rows = ArrayList<RowPlan>(lineCount)
            var currentFontPx = scaledBasePx
            if (lines.isEmpty()) {
                val title = current?.fallbackTitle ?: ""
                val subtitle = current?.fallbackSubtitle ?: ""
                if (title.isNotEmpty() && lineCount >= 1) {
                    val titleRow = layoutRow(
                        RawRow(
                            text = title,
                            baseFontPx = scaledBasePx,
                            minFontPx = scaledFloorPx,
                            bold = true,
                            role = RowRole.FALLBACK_TITLE,
                            words = emptyList(),
                            lineStartMs = 0L,
                            lineEndMs = 0L,
                        ),
                        maxTextWidth,
                    )
                    rows.add(titleRow)
                    currentFontPx = titleRow.fontPx
                }
                if (subtitle.isNotEmpty() && lineCount >= 2) {
                    val subtitleBase = currentFontPx * NEXT_FONT_SCALE
                    rows.add(
                        layoutRow(
                            RawRow(
                                text = subtitle,
                                baseFontPx = subtitleBase,
                                minFontPx = minOf(scaledFloorPx * NEXT_FONT_SCALE, subtitleBase),
                                bold = false,
                                role = RowRole.FALLBACK_SUBTITLE,
                                words = emptyList(),
                                lineStartMs = 0L,
                                lineEndMs = 0L,
                            ),
                            maxTextWidth,
                        ),
                    )
                }
            } else {
                val active = lines.getOrNull(activeIndex)
                if (active != null) {
                    val wordJoined = if (active.words.isNotEmpty()) {
                        active.words.joinToString("") { it.text }
                    } else {
                        ""
                    }
                    val text = wordJoined.ifEmpty { active.text }
                    if (text.isNotBlank()) {
                        val currentRow = layoutRow(
                            RawRow(
                                text = text,
                                baseFontPx = scaledBasePx,
                                minFontPx = scaledFloorPx,
                                bold = true,
                                role = RowRole.CURRENT,
                                words = if (wordJoined.isNotEmpty()) active.words else emptyList(),
                                lineStartMs = active.timeMs,
                                lineEndMs = active.endMs,
                            ),
                            maxTextWidth,
                        )
                        rows.add(currentRow)
                        currentFontPx = currentRow.fontPx
                    }
                }
                // 当前活动行 + 后续最多 lineCount-1 行（非当前行用 baseColor）。
                // 后续行以上一行实际字号（含窄屏自动缩小结果）为基准，避免
                // 长第二行缩小后第三行反而更大。
                var previousNextFontPx = currentFontPx
                for (offset in 1 until lineCount) {
                    val next = lines.getOrNull(activeIndex + offset) ?: break
                    val nextText = next.text.ifEmpty {
                        if (next.words.isNotEmpty()) next.words.joinToString("") { it.text } else ""
                    }
                    if (nextText.isBlank()) continue
                    val ratio = if (offset == 1) {
                        NEXT_FONT_SCALE
                    } else {
                        THIRD_FONT_SCALE / NEXT_FONT_SCALE
                    }
                    val nextBase = previousNextFontPx * ratio
                    val nextMin = if (offset == 1) {
                        scaledFloorPx * NEXT_FONT_SCALE
                    } else {
                        scaledFloorPx * THIRD_FONT_SCALE
                    }
                    val nextRow = layoutRow(
                        RawRow(
                            text = nextText,
                            baseFontPx = nextBase,
                            minFontPx = minOf(nextMin, nextBase),
                            bold = false,
                            role = RowRole.NEXT,
                            words = emptyList(),
                            lineStartMs = next.timeMs,
                            lineEndMs = next.endMs,
                        ),
                        maxTextWidth,
                    )
                    rows.add(nextRow)
                    previousNextFontPx = nextRow.fontPx
                }
            }
            return rows
        }

        fun heightOf(rows: List<RowPlan>): Float {
            var height = 0f
            for ((index, row) in rows.withIndex()) {
                if (index > 0) height += rowGap
                height += row.descent - row.ascent
            }
            return height
        }

        val maxPanelHeight = (safeArea.height * MAX_PANEL_HEIGHT_RATIO).coerceAtLeast(1f)
        val maxContentHeight = (maxPanelHeight - 2f * paddingV).coerceAtLeast(1f)
        val minScale = (MIN_FONT_SP / baseFontSp).coerceIn(0.05f, 1f)
        var fontScale = 1f
        var rows = buildRows(fontScale)
        var contentHeight = heightOf(rows)
        var attempts = 0
        // 面板高度超过安全屏高 60% 时继续按比例缩字（下限 MIN_FONT_SP=8sp）。
        while (
            rows.isNotEmpty() &&
            contentHeight > maxContentHeight &&
            attempts < MAX_HEIGHT_SCALE_ATTEMPTS &&
            fontScale > minScale + 0.0005f
        ) {
            val target = (fontScale * (maxContentHeight / contentHeight))
                .coerceAtMost(fontScale * 0.99f)
            val nextScale = maxOf(target, minScale)
            if (nextScale >= fontScale - 0.0005f) break
            fontScale = nextScale
            rows = buildRows(fontScale)
            contentHeight = heightOf(rows)
            attempts += 1
        }

        var contentWidth = 0f
        for (row in rows) {
            if (row.widthPx > contentWidth) contentWidth = row.widthPx
        }
        if (rows.isEmpty()) {
            // 无任何可绘制文字时保留可触摸关闭的最小面板。
            contentWidth = 0f
            contentHeight = CLOSE_HOTSPOT_DP * density
        }
        val minPanelWidth = minOf(maxPanelWidth, MIN_PANEL_WIDTH_DP * density)
        val panelWidth = (contentWidth + paddingH + closeReserve)
            .coerceAtMost(maxPanelWidth)
            .coerceAtLeast(minPanelWidth)
        val panelHeight = (contentHeight + 2f * paddingV).coerceAtMost(maxPanelHeight)
        return OverlayPlan(
            rows = rows,
            panelWidth = panelWidth.roundToInt().coerceAtLeast(1),
            panelHeight = panelHeight.roundToInt().coerceAtLeast(1),
        )
    }

    private fun layoutRow(raw: RawRow, maxTextWidth: Float): RowPlan {
        val p = measurePaint
        p.typeface = if (raw.bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        var fontPx = raw.baseFontPx
        p.textSize = fontPx
        var width = measureRawWidth(p, raw)
        if (width > maxTextWidth && width > 0f) {
            val scaled = raw.baseFontPx * (maxTextWidth / width)
            val floor = minOf(raw.minFontPx, raw.baseFontPx)
            fontPx = scaled.coerceIn(floor, raw.baseFontPx)
            p.textSize = fontPx
            width = measureRawWidth(p, raw)
        }
        val words = ArrayList<WordSpan>(raw.words.size)
        var displayText = raw.text
        if (raw.words.isNotEmpty()) {
            var x = 0f
            for (word in raw.words) {
                if (word.text.isEmpty()) continue
                val wordWidth = p.measureText(word.text)
                if (wordWidth <= 0f) continue
                if (x + wordWidth <= maxTextWidth + 0.5f) {
                    words.add(WordSpan(word.text, word.startMs, word.endMs, x, wordWidth))
                    x += wordWidth
                } else {
                    val remaining = maxTextWidth - x
                    if (remaining > 0.5f) {
                        val truncated = TextUtils.ellipsize(
                            word.text,
                            p,
                            remaining,
                            TextUtils.TruncateAt.END,
                        )?.toString().orEmpty()
                        if (truncated.isNotEmpty()) {
                            val truncatedWidth = p.measureText(truncated)
                            if (truncatedWidth > 0f) {
                                words.add(
                                    WordSpan(
                                        truncated,
                                        word.startMs,
                                        word.endMs,
                                        x,
                                        truncatedWidth,
                                    ),
                                )
                                x += truncatedWidth
                            }
                        }
                    }
                    break
                }
            }
            displayText = words.joinToString("") { it.text }
            width = x
        } else {
            if (p.measureText(displayText) > maxTextWidth + 0.5f) {
                displayText = TextUtils.ellipsize(
                    displayText,
                    p,
                    maxTextWidth,
                    TextUtils.TruncateAt.END,
                )?.toString() ?: displayText
            }
            width = p.measureText(displayText)
        }
        val fm = p.fontMetrics
        return RowPlan(
            text = displayText,
            fontPx = fontPx,
            bold = raw.bold,
            widthPx = width,
            ascent = fm.ascent,
            descent = fm.descent,
            role = raw.role,
            words = words,
            lineStartMs = raw.lineStartMs,
            lineEndMs = raw.lineEndMs,
        )
    }

    private fun measureRawWidth(paint: TextPaint, raw: RawRow): Float {
        if (raw.words.isEmpty()) return paint.measureText(raw.text)
        var total = 0f
        for (word in raw.words) {
            if (word.text.isNotEmpty()) total += paint.measureText(word.text)
        }
        return total
    }
}
