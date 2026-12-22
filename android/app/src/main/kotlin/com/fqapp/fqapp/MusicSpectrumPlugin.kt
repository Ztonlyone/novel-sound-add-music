package com.fqapp.fqapp

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.audiofx.Visualizer
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.hypot
import kotlin.math.roundToInt

/** 本地音乐频谱通道名（Dart 侧：lib/services/music_spectrum.dart）。 */
private const val MUSIC_SPECTRUM_METHOD_CHANNEL = "fqapp/music_spectrum"
private const val MUSIC_SPECTRUM_FRAMES_CHANNEL = "fqapp/music_spectrum/frames"
private const val MUSIC_SPECTRUM_LOG_TAG = "MusicSpectrum"

/**
 * 与 NativePlayerPlugin 的 7412、AiRequestPlugin 的 7413 错开，保证
 * Activity 转发权限结果时本插件只认领自己的请求。
 */
private const val REQUEST_RECORD_AUDIO = 7414

/**
 * android.util.Log 在 JVM 单测（android.jar stubs）里没有桩会抛错；日志只是
 * 旁路，任何日志失败都不能影响播放器/频谱流程。
 */
private fun spectrumLogInfo(message: String) {
    runCatching { Log.i(MUSIC_SPECTRUM_LOG_TAG, message) }
}

private fun spectrumLogWarn(message: String, error: Throwable? = null) {
    runCatching {
        if (error != null) {
            Log.w(MUSIC_SPECTRUM_LOG_TAG, message, error)
        } else {
            Log.w(MUSIC_SPECTRUM_LOG_TAG, message)
        }
    }
}

/**
 * 本地音乐「频谱可视化」原生桥：通道 `fqapp/music_spectrum` +
 * 事件通道 `fqapp/music_spectrum/frames`。
 *
 * 采用系统 [Visualizer] 捕获当前音乐播放器的 audioSession 输出（需要
 * `RECORD_AUDIO` 权限，仅用于 FFT 幅值分析，不录制也不落盘）。
 *
 * 方法：
 * - `start` -> `{started, granted, reason?}`（无活动音乐会话时 returned
 *   `started=true`，等播放器创建后由 [MusicSpectrumController] 自动挂载）
 * - `stop` -> null
 *
 * 事件：
 * - `{type:"frame", fft:List<Int>, samplingRate:Int}`
 * - `{type:"stopped", reason:"session"}`
 */
internal class MusicSpectrumPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    ActivityAware,
    PluginRegistry.RequestPermissionsResultListener {

    private var appContext: Context? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingPermissionResult: MethodChannel.Result? = null

    @Volatile
    private var attachedToEngine = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        try {
            attachedToEngine = true
            appContext = binding.applicationContext
            try {
                methodChannel?.setMethodCallHandler(null)
            } catch (error: Throwable) {
                spectrumLogWarn("old method handler cleanup failed: ${error.javaClass.simpleName}", error)
            }
            try {
                eventChannel?.setStreamHandler(null)
            } catch (error: Throwable) {
                spectrumLogWarn("old stream handler cleanup failed: ${error.javaClass.simpleName}", error)
            }
            val method = MethodChannel(binding.binaryMessenger, MUSIC_SPECTRUM_METHOD_CHANNEL)
            method.setMethodCallHandler(this)
            methodChannel = method
            val frames = EventChannel(binding.binaryMessenger, MUSIC_SPECTRUM_FRAMES_CHANNEL)
            frames.setStreamHandler(this)
            eventChannel = frames
        } catch (error: Throwable) {
            spectrumLogWarn("onAttachedToEngine failed: ${error.javaClass.simpleName}", error)
            attachedToEngine = false
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        try {
            attachedToEngine = false
            try {
                activityBinding?.removeRequestPermissionsResultListener(this)
            } catch (error: Throwable) {
                spectrumLogWarn("remove permission listener failed: ${error.javaClass.simpleName}", error)
            }
            activityBinding = null
            // 引擎已卸载：在途权限请求不再回调（旧 result 已失效）。
            pendingPermissionResult = null
            try {
                MusicSpectrumController.onEngineDetached()
            } catch (error: Throwable) {
                spectrumLogWarn("spectrum detach failed: ${error.javaClass.simpleName}", error)
            }
            try {
                methodChannel?.setMethodCallHandler(null)
            } catch (error: Throwable) {
                spectrumLogWarn("clear method handler failed: ${error.javaClass.simpleName}", error)
            }
            try {
                eventChannel?.setStreamHandler(null)
            } catch (error: Throwable) {
                spectrumLogWarn("clear stream handler failed: ${error.javaClass.simpleName}", error)
            }
            methodChannel = null
            eventChannel = null
            appContext = null
        } catch (error: Throwable) {
            spectrumLogWarn("onDetachedFromEngine failed: ${error.javaClass.simpleName}", error)
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        detachActivity()
    }

    override fun onDetachedFromActivity() {
        detachActivity()
    }

    private fun attachActivity(binding: ActivityPluginBinding) {
        try {
            try {
                activityBinding?.removeRequestPermissionsResultListener(this)
            } catch (error: Throwable) {
                spectrumLogWarn("remove old permission listener failed: ${error.javaClass.simpleName}", error)
            }
            activityBinding = binding
            binding.addRequestPermissionsResultListener(this)
        } catch (error: Throwable) {
            spectrumLogWarn("attach activity failed: ${error.javaClass.simpleName}", error)
        }
    }

    /**
     * 旋转/配置变化不打断已运行的频谱采集；但等待中的权限弹窗会随 Activity
     * 销毁丢失结果回调——按契约放弃本次请求（回 `no_activity`）并清
     * wanted/authorized，避免 Dart 永久挂起。引擎 detach/stop 才释放采集。
     */
    private fun detachActivity() {
        try {
            try {
                activityBinding?.removeRequestPermissionsResultListener(this)
            } catch (error: Throwable) {
                spectrumLogWarn("remove permission listener failed: ${error.javaClass.simpleName}", error)
            }
            activityBinding = null
            val pending = pendingPermissionResult
            if (pending != null) {
                pendingPermissionResult = null
                try {
                    MusicSpectrumController.cancelStart()
                } catch (error: Throwable) {
                    spectrumLogWarn("cancel start failed: ${error.javaClass.simpleName}", error)
                }
                if (attachedToEngine) {
                    spectrumLogWarn("activity detached while waiting for record audio permission")
                    safeReply(
                        pending,
                        startResult(started = false, granted = false, reason = "no_activity"),
                    )
                }
            }
        } catch (error: Throwable) {
            spectrumLogWarn("detach activity failed: ${error.javaClass.simpleName}", error)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_RECORD_AUDIO) return false
        // 先取局部引用再清空，异常兜底时仍可回包，避免 Dart start Future 永久悬挂。
        val pending = pendingPermissionResult
        pendingPermissionResult = null
        if (pending == null) return true
        try {
            val granted =
                grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (!attachedToEngine) {
                MusicSpectrumController.cancelStart()
                return true
            }
            if (!granted) {
                MusicSpectrumController.cancelStart()
                spectrumLogWarn("record audio permission denied")
                safeReply(
                    pending,
                    startResult(started = false, granted = false, reason = "no_permission"),
                )
                return true
            }
            if (!MusicSpectrumController.isWanted()) {
                // 已被 stop/onCancel/后台取消：清掉授权标记，不重新启用采集。
                MusicSpectrumController.cancelStart()
                spectrumLogInfo("record audio permission granted after start cancelled")
                safeReply(
                    pending,
                    startResult(started = false, granted = true, reason = "cancelled"),
                )
                return true
            }
            MusicSpectrumController.markAuthorized()
            val started = MusicSpectrumController.activate()
            if (started) {
                spectrumLogInfo("record audio permission granted; spectrum active")
                safeReply(pending, startResult(started = true, granted = true))
            } else {
                spectrumLogWarn("record audio permission granted but visualizer unavailable")
                safeReply(
                    pending,
                    startResult(started = false, granted = true, reason = "unavailable"),
                )
            }
        } catch (error: Throwable) {
            spectrumLogWarn("onRequestPermissionsResult failed: ${error.javaClass.simpleName}", error)
            cancelControllerQuietly()
            if (attachedToEngine) {
                // pending 已清空，异常路径也必须回 unavailable，Dart 才不会挂起。
                safeReply(
                    pending,
                    startResult(started = false, granted = false, reason = "unavailable"),
                )
            }
        }
        return true
    }

    private fun cancelControllerQuietly() {
        try {
            MusicSpectrumController.cancelStart()
        } catch (error: Throwable) {
            spectrumLogWarn("cancel start failed: ${error.javaClass.simpleName}", error)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val method = call.method
        try {
            when (method) {
                "start" -> handleStart(result)
                "stop" -> handleStop(result)
                else -> result.notImplemented()
            }
        } catch (error: Throwable) {
            spectrumLogWarn("onMethodCall $method failed: ${error.javaClass.simpleName}", error)
            when (method) {
                "start" -> safeReply(
                    result,
                    startResult(started = false, granted = false, reason = "unavailable"),
                )
                "stop" -> try {
                    result.success(null)
                } catch (replyError: Throwable) {
                    spectrumLogWarn("stop error reply failed: ${replyError.javaClass.simpleName}", replyError)
                }
                else -> Unit
            }
        }
    }

    private fun handleStart(result: MethodChannel.Result) {
        val context = appContext
        if (context == null) {
            spectrumLogWarn("start unavailable: no application context")
            cancelControllerQuietly()
            safeReply(result, startResult(started = false, granted = false, reason = "unavailable"))
            return
        }
        val granted = try {
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED
        } catch (error: Throwable) {
            spectrumLogWarn("checkSelfPermission failed: ${error.javaClass.simpleName}", error)
            cancelControllerQuietly()
            safeReply(result, startResult(started = false, granted = false, reason = "unavailable"))
            return
        }
        if (granted) {
            val started = try {
                // 纵深防御：系统确认已授权后才置 authorized，再启用采集。
                MusicSpectrumController.markAuthorized()
                MusicSpectrumController.activate()
            } catch (error: Throwable) {
                spectrumLogWarn("activate failed: ${error.javaClass.simpleName}", error)
                cancelControllerQuietly()
                false
            }
            if (started) {
                spectrumLogInfo("start ok")
                safeReply(result, startResult(started = true, granted = true))
            } else {
                spectrumLogWarn("start unavailable: visualizer failed")
                safeReply(
                    result,
                    startResult(started = false, granted = true, reason = "unavailable"),
                )
            }
            return
        }
        if (pendingPermissionResult != null) {
            try {
                result.error("START_BUSY", "频谱授权请求进行中", null)
            } catch (error: Throwable) {
                spectrumLogWarn("START_BUSY reply failed: ${error.javaClass.simpleName}", error)
            }
            return
        }
        val currentActivity = activityBinding?.activity
        if (currentActivity == null) {
            spectrumLogWarn("start unavailable: no activity for permission request")
            cancelControllerQuietly()
            safeReply(result, startResult(started = false, granted = false, reason = "no_activity"))
            return
        }
        pendingPermissionResult = result
        try {
            MusicSpectrumController.beginPermissionRequest()
            ActivityCompat.requestPermissions(
                currentActivity,
                arrayOf(Manifest.permission.RECORD_AUDIO),
                REQUEST_RECORD_AUDIO,
            )
            spectrumLogInfo("requesting record audio permission")
        } catch (error: Throwable) {
            pendingPermissionResult = null
            cancelControllerQuietly()
            spectrumLogWarn("request permission failed: ${error.javaClass.simpleName}", error)
            safeReply(result, startResult(started = false, granted = false, reason = "unavailable"))
        }
    }

    private fun handleStop(result: MethodChannel.Result) {
        try {
            MusicSpectrumController.stop()
            spectrumLogInfo("stop ok")
        } catch (error: Throwable) {
            spectrumLogWarn("stop failed: ${error.javaClass.simpleName}", error)
        }
        try {
            result.success(null)
        } catch (error: Throwable) {
            spectrumLogWarn("stop reply failed: ${error.javaClass.simpleName}", error)
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        try {
            MusicSpectrumController.onListen(events)
            spectrumLogInfo("frames listen")
        } catch (error: Throwable) {
            spectrumLogWarn("onListen failed: ${error.javaClass.simpleName}", error)
        }
    }

    override fun onCancel(arguments: Any?) {
        try {
            MusicSpectrumController.onCancel()
            spectrumLogInfo("frames cancel; capture stopped")
        } catch (error: Throwable) {
            spectrumLogWarn("onCancel failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun startResult(
        started: Boolean,
        granted: Boolean,
        reason: String? = null,
    ): Map<String, Any> {
        val payload = HashMap<String, Any>(3)
        payload["started"] = started
        payload["granted"] = granted
        if (reason != null) payload["reason"] = reason
        return payload
    }

    private fun safeReply(result: MethodChannel.Result, payload: Map<String, Any>) {
        try {
            result.success(payload)
        } catch (error: Throwable) {
            spectrumLogWarn("permission/start reply failed: ${error.javaClass.simpleName}", error)
        }
    }
}

/**
 * 进程内共享的系统 [Visualizer] 状态与生命周期钩子（本地音乐会话）。
 *
 * 会话归属与 [MusicAudioFxController] 对齐：只有本地音乐播放器
 * （`audioOnly && musicFx`）带非零 audioSessionId 进入
 * [onPlayerCreated]/[onPlayerReleased]；听书/朗读等其它播放器不触碰。
 *
 * 所有公开方法 `@Synchronized`（以本 object 为锁）；FFT 回调线程只读取
 * `@Volatile` 状态并使用独立的节流锁，不在 controller 锁内阻塞——这样
 * 主线程调用 `Visualizer.release()` 时不会与回调线程死锁。
 */
internal object MusicSpectrumController {
    private const val TARGET_CAPTURE_SIZE = 512
    private const val DEFAULT_CAPTURE_RATE_MILLIHZ = 20_000
    private const val MAX_CAPTURE_RATE_MILLIHZ = 30_000
    private const val MIN_FRAME_INTERVAL_MS = 33L
    private const val DEFAULT_REASON_SESSION = "session"

    /** 仅保护节流时间戳；绝不在持有它时调用 Visualizer.release()。 */
    private val throttleLock = Any()

    /** 每次新建 Visualizer 后记录一次首帧日志（便于实机核对 samplingRate 单位）。 */
    private val firstFrameLogged = AtomicBoolean(false)

    @Volatile
    private var wanted = false

    /**
     * 纵深防御：只有本次 `start`/权限结果确认 `RECORD_AUDIO` 已授予后才为 true。
     * 权限待决期间 `wanted=true` 但 `authorized=false`，任何钩子（onListen/
     * onPlayerCreated）都不得创建/启用 Visualizer；stop/onCancel/cancelStart/
     * onEngineDetached 一律清 false。
     */
    @Volatile
    private var authorized = false

    @Volatile
    private var capturing = false

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var mainHandler: Handler? = null

    private var activeSessionId = 0
    private var visualizer: Visualizer? = null
    private var lastFrameAtMs = 0L

    private val captureListener = object : Visualizer.OnDataCaptureListener {
        override fun onWaveFormDataCapture(
            visualizer: Visualizer?,
            waveform: ByteArray?,
            samplingRate: Int,
        ) {
            // 仅订阅 FFT：setDataCaptureListener(..., waveform = false, fft = true)。
        }

        override fun onFftDataCapture(
            visualizer: Visualizer?,
            fft: ByteArray?,
            samplingRate: Int,
        ) {
            handleFftCapture(fft, samplingRate)
        }
    }

    /**
     * 开启采集意愿并尽量创建 Visualizer。无活动音乐会话时只置 `wanted`
     * 并返回 true（等 `onPlayerCreated` 自动挂载）；有会话但 Visualizer 创建
     * 失败时回退 `wanted=false` 并返回 false（`start` 回 unavailable）。
     */
    @Synchronized
    fun activate(): Boolean {
        wanted = true
        authorized = true
        val session = activeSessionId
        if (session <= 0) {
            if (visualizer != null) releaseVisualizerLocked()
            spectrumLogInfo("active; waiting for player session")
            return true
        }
        return try {
            if (ensureVisualizerLocked()) {
                spectrumLogInfo("active session=$session")
                true
            } else {
                wanted = false
                spectrumLogWarn("activate failed: visualizer unavailable session=$session")
                false
            }
        } catch (error: Throwable) {
            wanted = false
            spectrumLogWarn(
                "activate failed session=$session: ${error.javaClass.simpleName}",
                error,
            )
            false
        }
    }

    /** 权限尚未授予：只记下采集意愿，不置 `authorized`，等 `onRequestPermissionsResult` 再启用。 */
    @Synchronized
    fun beginPermissionRequest() {
        try {
            wanted = true
            // 权限待决（可能刚被系统回收）：撤销旧授权标记并停掉已有采集。
            authorized = false
            if (visualizer != null) releaseVisualizerLocked()
            spectrumLogInfo("permission requested session=$activeSessionId")
        } catch (error: Throwable) {
            spectrumLogWarn("beginPermissionRequest failed: ${error.javaClass.simpleName}", error)
        }
    }

    /** 权限请求被拒/取消/Activity 销毁/请求异常：撤销采集意愿与授权标记并释放。 */
    @Synchronized
    fun cancelStart() {
        try {
            wanted = false
            authorized = false
            releaseVisualizerLocked()
        } catch (error: Throwable) {
            spectrumLogWarn("cancelStart failed: ${error.javaClass.simpleName}", error)
        }
    }

    @Synchronized
    fun isWanted(): Boolean = wanted

    /** 仅在 `checkSelfPermission == GRANTED` 或权限结果 granted 后标记已授权。 */
    @Synchronized
    fun markAuthorized() {
        authorized = true
    }

    /**
     * 确保当前活动会话上有已启用的 Visualizer。
     * 无会话时不失败（返回 true）；失败时释放半成品并返回 false。
     */
    @Synchronized
    fun ensureVisualizer(): Boolean {
        if (!authorized) return false
        return try {
            ensureVisualizerLocked()
        } catch (error: Throwable) {
            spectrumLogWarn("ensureVisualizer failed: ${error.javaClass.simpleName}", error)
            false
        }
    }

    /**
     * 播放器创建：记录会话；仅在已 wanted 且已授权时尝试挂载 Visualizer
     * （失败只日志）。注意钩子在播放器 prepare 之前触发：切换到新播放器
     * 会话会释放上一个会话的 Visualizer（与均衡器同型的固有钩子时序）。
     */
    @Synchronized
    fun onPlayerCreated(sessionId: Int) {
        if (sessionId <= 0) return
        try {
            if (sessionId != activeSessionId) {
                releaseVisualizerLocked()
                activeSessionId = sessionId
            }
            spectrumLogInfo(
                "player created session=$sessionId wanted=$wanted authorized=$authorized"
            )
            if (wanted && authorized) {
                if (!ensureVisualizerLocked()) {
                    spectrumLogWarn("onPlayerCreated visualizer unavailable session=$sessionId")
                }
            } else if (wanted) {
                // 权限待决：不尝试创建/启用 Visualizer，等授权结果再走 activate/onListen。
                spectrumLogInfo("player created session=$sessionId; waiting for authorization")
            }
        } catch (error: Throwable) {
            spectrumLogWarn("onPlayerCreated failed: ${error.javaClass.simpleName}", error)
        }
    }

    /**
     * 播放器 prepare 完成后的二次挂载（覆盖「先开频谱再点播」：onPlayerCreated
     * 发生在 prepare 前，有时 Visualizer 要等 prepare/音频输出就绪后才建得成）。
     * 仅在仍 wanted && authorized 且当前会话尚无 Visualizer 时重试；失败只日志，
     * 不改 wanted。
     */
    @Synchronized
    fun onPlayerPrepared(sessionId: Int) {
        if (sessionId <= 0 || sessionId != activeSessionId) return
        if (!wanted || !authorized || visualizer != null) return
        try {
            if (ensureVisualizerLocked()) {
                spectrumLogInfo("onPlayerPrepared visualizer attached session=$sessionId")
            } else {
                spectrumLogWarn("onPlayerPrepared visualizer unavailable session=$sessionId")
            }
        } catch (error: Throwable) {
            spectrumLogWarn("onPlayerPrepared failed: ${error.javaClass.simpleName}", error)
        }
    }

    /**
     * 播放器释放：匹配当前会话时释放 Visualizer 并清空会话；仅当确实采集过
     * （曾创建出 Visualizer）且仍 wanted、事件流有消费者时，通知 Dart
     * `stopped(session)`（保持 `wanted`，下个音乐会话创建时自动重挂）。
     * 权限待决/未授权阶段从未采集，不发 `stopped`。
     */
    @Synchronized
    fun onPlayerReleased(sessionId: Int) {
        if (sessionId <= 0 || sessionId != activeSessionId) return
        try {
            val hadCapture = visualizer != null
            releaseVisualizerLocked()
            activeSessionId = 0
            if (hadCapture && wanted && eventSink != null) {
                spectrumLogInfo("player released session=$sessionId -> stopped($DEFAULT_REASON_SESSION)")
                emitStoppedLocked(DEFAULT_REASON_SESSION)
            } else {
                spectrumLogInfo(
                    "player released session=$sessionId hadCapture=$hadCapture wanted=$wanted"
                )
            }
        } catch (error: Throwable) {
            spectrumLogWarn("onPlayerReleased failed: ${error.javaClass.simpleName}", error)
        }
    }

    /** 引擎卸载：释放全部状态（幂等）。 */
    @Synchronized
    fun onEngineDetached() {
        try {
            wanted = false
            authorized = false
            activeSessionId = 0
            releaseVisualizerLocked()
            eventSink = null
            mainHandler = null
            spectrumLogInfo("engine detached")
        } catch (error: Throwable) {
            spectrumLogWarn("onEngineDetached failed: ${error.javaClass.simpleName}", error)
        }
    }

    /** Dart `stop`：停采并释放 Visualizer；保留 activeSessionId 供同一播放器再次开启。 */
    @Synchronized
    fun stop() {
        try {
            wanted = false
            authorized = false
            releaseVisualizerLocked()
            spectrumLogInfo("stop session=$activeSessionId")
        } catch (error: Throwable) {
            spectrumLogWarn("stop failed: ${error.javaClass.simpleName}", error)
        }
    }

    /** 事件流订阅：记录 sink；仅当已 wanted 且已授权、有活动会话时补建 Visualizer。 */
    @Synchronized
    fun onListen(sink: EventChannel.EventSink?) {
        try {
            eventSink = sink
            if (sink != null && wanted && authorized && activeSessionId > 0) {
                if (!ensureVisualizerLocked()) {
                    spectrumLogWarn("onListen visualizer unavailable session=$activeSessionId")
                }
            }
        } catch (error: Throwable) {
            spectrumLogWarn("onListen failed: ${error.javaClass.simpleName}", error)
        }
    }

    /** 事件流取消：无消费者不采集，按停止处理并释放 Visualizer。 */
    @Synchronized
    fun onCancel() {
        try {
            eventSink = null
            wanted = false
            authorized = false
            releaseVisualizerLocked()
            spectrumLogInfo("cancel -> stopped session=$activeSessionId")
        } catch (error: Throwable) {
            spectrumLogWarn("onCancel failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun ensureVisualizerLocked(): Boolean {
        // 纵深防御：未确认授权时绝不构造/启用 Visualizer（即使调用方漏判）。
        if (!authorized) return false
        if (visualizer != null) return true
        val session = activeSessionId
        if (session <= 0) return true
        var created: Visualizer? = null
        return try {
            // SDK 仅公开单参构造（priority 固定为 0，等价于内部 2 参构造）。
            val viz = Visualizer(session)
            created = viz
            val captureSize = chooseCaptureSize()
            try {
                val sizeStatus = viz.setCaptureSize(captureSize)
                if (sizeStatus != Visualizer.SUCCESS) {
                    // 设置失败不判不可用：后续监听/启用若能用默认尺寸仍可工作。
                    spectrumLogWarn("setCaptureSize($captureSize) status=$sizeStatus session=$session")
                }
            } catch (error: Throwable) {
                spectrumLogWarn(
                    "setCaptureSize($captureSize) failed: ${error.javaClass.simpleName} session=$session",
                    error,
                )
            }
            val maxRate = try {
                Visualizer.getMaxCaptureRate()
            } catch (error: Throwable) {
                spectrumLogWarn("getMaxCaptureRate failed: ${error.javaClass.simpleName}", error)
                0
            }
            val rateMilliHz = if (maxRate > 0) {
                minOf(MAX_CAPTURE_RATE_MILLIHZ, maxRate)
            } else {
                DEFAULT_CAPTURE_RATE_MILLIHZ
            }
            val listenerStatus = viz.setDataCaptureListener(captureListener, rateMilliHz, false, true)
            if (listenerStatus != Visualizer.SUCCESS) {
                spectrumLogWarn("setDataCaptureListener status=$listenerStatus session=$session")
                releaseFailedVisualizerLocked(viz)
                return false
            }
            val enableStatus = viz.setEnabled(true)
            if (enableStatus != Visualizer.SUCCESS) {
                spectrumLogWarn("setEnabled(true) status=$enableStatus session=$session")
                releaseFailedVisualizerLocked(viz)
                return false
            }
            visualizer = viz
            resetThrottle()
            capturing = true
            spectrumLogInfo(
                "visualizer created session=$session captureSize=$captureSize rateMilliHz=$rateMilliHz"
            )
            true
        } catch (error: Throwable) {
            spectrumLogWarn(
                "visualizer create failed session=$session: ${error.javaClass.simpleName}",
                error,
            )
            created?.let { releaseFailedVisualizerLocked(it) }
            false
        }
    }

    private fun chooseCaptureSize(): Int {
        return try {
            val range = Visualizer.getCaptureSizeRange()
            if (range == null || range.isEmpty()) {
                TARGET_CAPTURE_SIZE
            } else {
                val min = range[0]
                val max = if (range.size > 1) range[1] else range[0]
                when {
                    min <= 0 || max < min -> TARGET_CAPTURE_SIZE
                    TARGET_CAPTURE_SIZE in min..max -> TARGET_CAPTURE_SIZE
                    else -> {
                        val lower = Integer.highestOneBit(max)
                        if (lower in min..max) {
                            lower
                        } else {
                            var upper = 1
                            while (upper < min && upper > 0) upper = upper shl 1
                            if (upper in min..max) upper else TARGET_CAPTURE_SIZE.coerceIn(min, max)
                        }
                    }
                }
            }
        } catch (error: Throwable) {
            spectrumLogWarn("getCaptureSizeRange failed: ${error.javaClass.simpleName}", error)
            TARGET_CAPTURE_SIZE
        }
    }

    private fun releaseFailedVisualizerLocked(viz: Visualizer) {
        runCatching { viz.release() }.onFailure { error ->
            spectrumLogWarn("failed visualizer release failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun releaseVisualizerLocked() {
        capturing = false
        val current = visualizer
        visualizer = null
        resetThrottle()
        if (current != null) {
            try {
                current.setDataCaptureListener(null, 0, false, false)
            } catch (error: Throwable) {
                spectrumLogWarn("clear capture listener failed: ${error.javaClass.simpleName}", error)
            }
            try {
                current.release()
            } catch (error: Throwable) {
                spectrumLogWarn("visualizer release failed: ${error.javaClass.simpleName}", error)
            }
        }
    }

    private fun resetThrottle() {
        synchronized(throttleLock) { lastFrameAtMs = 0L }
        firstFrameLogged.set(false)
    }

    private fun handleFftCapture(fft: ByteArray?, samplingRate: Int) {
        try {
            if (!capturing) return
            if (fft == null || fft.size < 2) return
            val sink = eventSink ?: return
            val now = spectrumElapsedRealtimeMs()
            synchronized(throttleLock) {
                if (lastFrameAtMs != 0L && now - lastFrameAtMs < MIN_FRAME_INTERVAL_MS) return
                lastFrameAtMs = now
            }
            val bins = fft.size / 2
            val amplitudes = ArrayList<Int>(bins)
            for (k in 0 until bins) {
                val re = fft[2 * k].toDouble()
                val im = fft[2 * k + 1].toDouble()
                val magnitude = hypot(re, im)
                val amplitude = ((magnitude / 181.0) * 255.0).roundToInt().coerceIn(0, 255)
                amplitudes.add(amplitude)
            }
            // Android Visualizer.onFftDataCapture 的 samplingRate 单位是 milliHertz
            // （如 44100000），而 Dart 协议按 Hz 解析（如 44100）；mHz 最小 ~8,000,000、
            // Hz 最大 384,000，用 384,000 阈值安全归一。<=0 保持原值由 Dart 回退。
            val rateHz = if (samplingRate > 384_000) samplingRate / 1000 else samplingRate
            if (firstFrameLogged.compareAndSet(false, true)) {
                spectrumLogInfo(
                    "first frame fftBins=$bins rawSamplingRate=$samplingRate rateHz=$rateHz"
                )
            }
            val payload: Map<String, Any> = mapOf(
                "type" to "frame",
                "fft" to amplitudes,
                "samplingRate" to rateHz,
            )
            postToMain {
                if (!capturing || eventSink !== sink) return@postToMain
                try {
                    sink.success(payload)
                } catch (error: Throwable) {
                    spectrumLogWarn("frame event failed: ${error.javaClass.simpleName}", error)
                }
            }
        } catch (error: Throwable) {
            spectrumLogWarn("fft capture failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun emitStoppedLocked(reason: String) {
        val sink = eventSink ?: return
        val payload: Map<String, Any> = mapOf("type" to "stopped", "reason" to reason)
        postToMain {
            // stop/cancel/引擎卸载后丢弃排队中的 stopped，避免 Dart 已停止后又被置回 active。
            if (!wanted || eventSink !== sink) return@postToMain
            try {
                sink.success(payload)
            } catch (error: Throwable) {
                spectrumLogWarn("stopped event failed: ${error.javaClass.simpleName}", error)
            }
        }
    }

    private fun obtainMainHandler(): Handler? {
        mainHandler?.let { return it }
        return try {
            val created = Handler(Looper.getMainLooper())
            mainHandler = created
            created
        } catch (error: Throwable) {
            spectrumLogWarn("main handler unavailable: ${error.javaClass.simpleName}", error)
            null
        }
    }

    /**
     * 事件投递到主线程。节流已把帧率限制在 ≤30fps；这里是无背压的
     * fire-and-forget 队列（短时主线程卡顿只会让待处理事件略滞后，不做丢弃
     * 计数或阻塞回调线程，避免拖住音频采集线程）。
     */
    private fun postToMain(block: () -> Unit) {
        try {
            val handler = obtainMainHandler()
            if (handler == null) {
                spectrumLogWarn("main handler unavailable; event dropped")
                return
            }
            handler.post {
                try {
                    block()
                } catch (error: Throwable) {
                    spectrumLogWarn("main event failed: ${error.javaClass.simpleName}", error)
                }
            }
        } catch (error: Throwable) {
            spectrumLogWarn("post to main failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun spectrumElapsedRealtimeMs(): Long =
        runCatching { SystemClock.elapsedRealtime() }
            .getOrElse { System.nanoTime() / 1_000_000L }
}
