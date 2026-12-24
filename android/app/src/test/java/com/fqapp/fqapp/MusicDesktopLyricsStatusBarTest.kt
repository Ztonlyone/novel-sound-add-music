package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * 状态栏歌词 MVP 的纯函数与解析回归测试。
 *
 * 覆盖易静默退化的边界：宽度比例 / 水平偏移 / 垂直偏移 clamp、状态栏带
 * 资源回退、水平/垂直夹紧与 band 小于视图高度、模式 wire 值映射与样式
 * 载荷容错（非有限/类型错误/缺失）。不依赖 Android 运行时或 WindowManager。
 */
class MusicDesktopLyricsStatusBarTest {
    private val emulatorSafe = OverlaySafeArea(left = 0, top = 128, right = 1080, bottom = 2337)
    private val density = 2.625f // 420dpi / 160

    @Test fun `width fraction scales within bounds and falls back on non finite`() {
        assertEquals(648, computeStatusBarWidthPx(emulatorSafe, 0.6f))
        assertEquals(324, computeStatusBarWidthPx(emulatorSafe, 0.3f))
        assertEquals(1080, computeStatusBarWidthPx(emulatorSafe, 1.0f))
        assertEquals(1080, computeStatusBarWidthPx(emulatorSafe, 2.0f))
        assertEquals(324, computeStatusBarWidthPx(emulatorSafe, 0.1f))
        assertEquals(648, computeStatusBarWidthPx(emulatorSafe, Float.NaN))
        assertEquals(648, computeStatusBarWidthPx(emulatorSafe, Float.POSITIVE_INFINITY))
        val tiny = OverlaySafeArea(left = 0, top = 0, right = 1, bottom = 10)
        assertEquals(1, computeStatusBarWidthPx(tiny, 0.6f))
    }

    @Test fun `band height prefers safe top then status bar resource then 24dp`() {
        assertEquals(128, computeStatusBarBandHeightPx(emulatorSafe, 84, density))
        val noInset = OverlaySafeArea(left = 0, top = 0, right = 1080, bottom = 2337)
        assertEquals(84, computeStatusBarBandHeightPx(noInset, 84, density))
        assertEquals(63, computeStatusBarBandHeightPx(noInset, 0, density))
    }

    @Test fun `position matches emulator frames and clamps offsets`() {
        val (defaultX, defaultY) = computeStatusBarPosition(
            safe = emulatorSafe,
            density = density,
            bandHeightPx = 128,
            horizontalOffsetDp = 0f,
            verticalOffsetDp = 0f,
            viewWidth = 648,
            viewHeight = 83,
        )
        assertEquals(216, defaultX)
        assertEquals(23, defaultY)

        // 85% 宽（918px）+ 水平 +50dp：居中 81 + 131 被右边界夹紧到 162。
        val (wideX, wideY) = computeStatusBarPosition(
            safe = emulatorSafe,
            density = density,
            bandHeightPx = 128,
            horizontalOffsetDp = 50f,
            verticalOffsetDp = 7f,
            viewWidth = 918,
            viewHeight = 83,
        )
        assertEquals(162, wideX)
        assertEquals(41, wideY)

        // 负向偏移夹紧到安全区左/上边界。
        val (leftX, topY) = computeStatusBarPosition(
            safe = emulatorSafe,
            density = density,
            bandHeightPx = 128,
            horizontalOffsetDp = -120f,
            verticalOffsetDp = -12f,
            viewWidth = 648,
            viewHeight = 83,
        )
        assertEquals(0, leftX)
        assertEquals(0, topY)
    }

    @Test fun `position handles narrow safe area small band and bottom clamp`() {
        val narrow = OverlaySafeArea(left = 40, top = 0, right = 200, bottom = 400)
        val (narrowX, _) = computeStatusBarPosition(
            safe = narrow,
            density = 1f,
            bandHeightPx = 20,
            horizontalOffsetDp = 0f,
            verticalOffsetDp = 0f,
            viewWidth = 200,
            viewHeight = 40,
        )
        assertEquals(40, narrowX)

        val (smallBandX, smallBandY) = computeStatusBarPosition(
            safe = emulatorSafe,
            density = density,
            bandHeightPx = 20,
            horizontalOffsetDp = 0f,
            verticalOffsetDp = 0f,
            viewWidth = 648,
            viewHeight = 83,
        )
        assertEquals(216, smallBandX)
        assertEquals(0, smallBandY)

        val shortScreen = OverlaySafeArea(left = 0, top = 128, right = 1080, bottom = 248)
        val (_, bottomClampedY) = computeStatusBarPosition(
            safe = shortScreen,
            density = density,
            bandHeightPx = 400,
            horizontalOffsetDp = 0f,
            verticalOffsetDp = 12f,
            viewWidth = 200,
            viewHeight = 100,
        )
        assertEquals(148, bottomClampedY) // screenHeight 248 - viewHeight 100
    }

    @Test fun `mode wire values map statusbar capsule and fallback panel`() {
        assertEquals("statusbar", parseDesktopLyricsMode("statusbar"))
        assertEquals("statusbar", parseDesktopLyricsMode("statusBar"))
        assertEquals("statusbar", parseDesktopLyricsMode("  statusbar  "))
        assertEquals("capsule", parseDesktopLyricsMode("capsule"))
        assertEquals("capsule", parseDesktopLyricsMode("CAPSULE"))
        assertEquals("panel", parseDesktopLyricsMode("panel"))
        assertEquals("panel", parseDesktopLyricsMode(""))
        assertEquals("panel", parseDesktopLyricsMode(null))
        assertEquals("panel", parseDesktopLyricsMode(42))
    }

    @Test fun `bounded style float handles missing invalid and out of range`() {
        assertEquals(0.6f, parseBoundedStyleFloat(null, 0.6f, 0.3f, 1.0f))
        assertEquals(0.6f, parseBoundedStyleFloat("x", 0.6f, 0.3f, 1.0f))
        assertEquals(0.6f, parseBoundedStyleFloat(Double.NaN, 0.6f, 0.3f, 1.0f))
        assertEquals(0.6f, parseBoundedStyleFloat(Double.POSITIVE_INFINITY, 0.6f, 0.3f, 1.0f))
        assertEquals(0.3f, parseBoundedStyleFloat(0.1f, 0.6f, 0.3f, 1.0f))
        assertEquals(1.0f, parseBoundedStyleFloat(2.0, 0.6f, 0.3f, 1.0f))
        assertEquals(-120f, parseBoundedStyleFloat(-200, 0f, -120f, 120f))
        assertEquals(12f, parseBoundedStyleFloat(80L, 0f, -12f, 12f))
        assertEquals(0.85f, parseBoundedStyleFloat(0.85, 0.6f, 0.3f, 1.0f))
    }

    @Test fun `payload parses statusbar mode and style layout fields defensively`() {
        val raw = mapOf(
            "mode" to "statusBar",
            "positionMs" to 1234,
            "playing" to true,
            "fallbackTitle" to "Title",
            "style" to mapOf(
                "fontSize" to 29,
                "statusBarWidthFraction" to 0.955,
                "statusBarHorizontalOffset" to -200,
                "statusBarVerticalOffset" to 80,
            ),
        )
        val payload = parseDesktopLyricsPayload(raw)
        assertEquals("statusbar", payload.mode)
        assertEquals(1234L, payload.positionMs)
        assertEquals(true, payload.playing)
        assertEquals("Title", payload.fallbackTitle)
        assertEquals(0.955f, payload.style.statusBarWidthFraction, 0.0001f)
        assertEquals(-120f, payload.style.statusBarHorizontalOffset, 0.0001f)
        assertEquals(12f, payload.style.statusBarVerticalOffset, 0.0001f)

        val defaults = parseDesktopLyricsPayload(
            mapOf("style" to mapOf("statusBarWidthFraction" to "bad")),
        )
        assertEquals("panel", defaults.mode)
        assertEquals(0.6f, defaults.style.statusBarWidthFraction, 0.0001f)
        assertEquals(0f, defaults.style.statusBarHorizontalOffset, 0.0001f)
        assertEquals(0f, defaults.style.statusBarVerticalOffset, 0.0001f)

        assertEquals(
            "capsule",
            parseDesktopLyricsPayload(mapOf("mode" to "capsule")).mode,
        )
        assertEquals(
            "statusbar",
            parseDesktopLyricsPayload(mapOf("mode" to "  statusbar  ")).mode,
        )
        assertEquals(
            "panel",
            parseDesktopLyricsPayload(mapOf("mode" to " STATUS BAR ")).mode,
        )
    }
}
