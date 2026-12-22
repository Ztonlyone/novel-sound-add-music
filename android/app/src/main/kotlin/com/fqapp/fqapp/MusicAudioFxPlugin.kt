package com.fqapp.fqapp

import android.content.Context
import android.media.AudioManager
import android.media.audiofx.AudioEffect
import android.media.audiofx.Equalizer
import android.util.Log
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** 本地音乐均衡器通道名（Dart 侧：lib/services/music_audio_fx.dart）。 */
private const val MUSIC_AUDIO_FX_CHANNEL = "fqapp/music_audio_fx"
private const val MUSIC_AUDIO_FX_TAG = "MusicAudioFx"

/**
 * android.util.Log 在 JVM 单测（android.jar stubs）里没有实现，直接调用会抛
 * "not mocked"；日志永远只是旁路，不能把播放器/均衡器流程带崩。
 */
private fun fxLogInfo(message: String) {
    runCatching { Log.i(MUSIC_AUDIO_FX_TAG, message) }
}

private fun fxLogWarn(message: String, error: Throwable? = null) {
    runCatching {
        if (error != null) {
            Log.w(MUSIC_AUDIO_FX_TAG, message, error)
        } else {
            Log.w(MUSIC_AUDIO_FX_TAG, message)
        }
    }
}

/**
 * 本地音乐「均衡器」原生桥：通道 `fqapp/music_audio_fx`。
 *
 * 方法：
 * - `probe`：探测设备均衡器能力，返回 `{available, bands:[{index,centerHz,minMb,maxMb}]}`
 * - `apply`：`{enabled, levelsMb, sessionId?}` -> Boolean
 * - `setEnabled`：`{enabled}` -> Boolean
 * - `release`：释放当前 Equalizer -> null
 *
 * 所有方法都吞掉 Throwable 并降级，绝不把异常抛回 Flutter。
 */
internal class MusicAudioFxPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var appContext: Context? = null
    private var methodChannel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        methodChannel?.setMethodCallHandler(null)
        val channel = MethodChannel(binding.binaryMessenger, MUSIC_AUDIO_FX_CHANNEL)
        channel.setMethodCallHandler(this)
        methodChannel = channel
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        appContext = null
        try {
            MusicAudioFxController.onEngineDetached()
        } catch (error: Throwable) {
            fxLogWarn("onEngineDetached failed: ${error.javaClass.simpleName}", error)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "probe" -> result.success(safeProbe())
                "apply" -> result.success(safeApply(call))
                "setEnabled" -> result.success(safeSetEnabled(call))
                "release" -> {
                    safeRelease()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: Throwable) {
            // 连回包都失败（例如引擎已销毁）时也只记日志，不向外抛。
            fxLogWarn("onMethodCall ${call.method} reply failed: ${error.javaClass.simpleName}", error)
        }
    }

    private fun safeProbe(): Map<String, Any> {
        return try {
            val mapped = MusicAudioFxController.probe(appContext)
            val available = mapped["available"] == true
            val bandCount = (mapped["bands"] as? List<*>)?.size ?: 0
            fxLogInfo("probe -> available=$available bands=$bandCount")
            mapped
        } catch (error: Throwable) {
            fxLogWarn("probe failed: ${error.javaClass.simpleName}", error)
            MusicAudioFxController.unavailableProbeResult()
        }
    }

    private fun safeApply(call: MethodCall): Boolean {
        return try {
            val args = call.arguments as? Map<*, *>
            val enabled = (args?.get("enabled") as? Boolean) ?: false
            val rawLevels = args?.get("levelsMb") as? List<*>
            val levelsMb = ArrayList<Int>(rawLevels?.size ?: 0)
            if (rawLevels != null) {
                for (raw in rawLevels) {
                    levelsMb.add((raw as? Number)?.toInt() ?: 0)
                }
            }
            val sessionId = (args?.get("sessionId") as? Number)?.toInt() ?: 0
            val ok = MusicAudioFxController.apply(appContext, enabled, levelsMb, sessionId)
            fxLogInfo("apply enabled=$enabled levels=${levelsMb.size} sessionId=$sessionId -> $ok")
            ok
        } catch (error: Throwable) {
            fxLogWarn("apply failed: ${error.javaClass.simpleName}", error)
            false
        }
    }

    private fun safeSetEnabled(call: MethodCall): Boolean {
        return try {
            val args = call.arguments as? Map<*, *>
            val enabled = (args?.get("enabled") as? Boolean) ?: false
            val ok = MusicAudioFxController.setEnabled(enabled, appContext)
            fxLogInfo("setEnabled enabled=$enabled -> $ok")
            ok
        } catch (error: Throwable) {
            fxLogWarn("setEnabled failed: ${error.javaClass.simpleName}", error)
            false
        }
    }

    private fun safeRelease() {
        try {
            MusicAudioFxController.release()
            fxLogInfo("release ok")
        } catch (error: Throwable) {
            fxLogWarn("release failed: ${error.javaClass.simpleName}", error)
        }
    }
}

/**
 * 进程内共享的 Android Equalizer 状态与生命周期钩子。
 *
 * 会话归属：只有本地音乐播放器（`audioOnly && musicFx`）会在创建时通过
 * [ensureSessionId] 保证有非零 audioSessionId，并调用
 * [onPlayerCreated]/[onPlayerReleased] 维护 [activeSessionId]；听书/朗读等
 * 其他 audioOnly 播放器不触碰均衡器。Dart 侧的 `apply` 可显式带
 * `sessionId` 更新目标会话；没有活动会话时只探测能力，不创建 Equalizer、
 * 不缓存配置。
 *
 * 所有公开方法 `@Synchronized`（以本 object 为锁），内部统一 try/catch，
 * 任何异常都降级为「不可用 / false」并记录日志。
 */
internal object MusicAudioFxController {
    private const val DEFAULT_MIN_MB = -1500
    private const val DEFAULT_MAX_MB = 1500

    private data class BandInfo(
        val index: Int,
        val centerHz: Double,
        val minMb: Int,
        val maxMb: Int,
    )

    private data class ProbeSnapshot(
        val bands: List<BandInfo>,
    )

    private var equalizer: Equalizer? = null
    private var equalizerSessionId: Int = 0
    private var activeSessionId: Int = 0
    private var lastLevelsMb: List<Int> = emptyList()
    private var cachedProbe: ProbeSnapshot? = null

    /**
     * 给本地音乐播放器准备 audioSessionId：已有正数会话直接复用；否则从
     * AudioManager 生成一个并写回玩家，只有写回成功才返回该 id，写回失败
     * 仅记日志并返回 0（不记录未生效的会话）。JVM 单测里 mock context 的
     * getSystemService 返回 null、mock player 返回 0，此时返回 0 且不调用
     * setAudioSessionId。
     */
    @Synchronized
    fun ensureSessionId(player: ExoPlayer, context: Context?): Int {
        return try {
            val existing = player.audioSessionId
            if (existing > 0) {
                fxLogInfo("ensureSessionId existing=$existing")
                existing
            } else {
                val audioManager =
                    context?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                val generated = audioManager?.generateAudioSessionId() ?: 0
                if (generated > 0) {
                    val applied = runCatching { player.setAudioSessionId(generated) }
                    if (applied.isSuccess) {
                        fxLogInfo("ensureSessionId generated=$generated")
                        generated
                    } else {
                        applied.onFailure { error ->
                            fxLogWarn(
                                "setAudioSessionId($generated) failed: ${error.javaClass.simpleName}",
                                error,
                            )
                        }
                        fxLogWarn("ensureSessionId rejected generated=$generated")
                        0
                    }
                } else {
                    0
                }
            }
        } catch (error: Throwable) {
            fxLogWarn("ensureSessionId failed: ${error.javaClass.simpleName}", error)
            0
        }
    }

    /**
     * 播放器创建完成：记录活动会话、清空上一次的 levels 缓存，不自动创建
     * Equalizer（等 Dart 侧 apply/attachSession）。sessionId<=0 时忽略。
     */
    @Synchronized
    fun onPlayerCreated(sessionId: Int) {
        if (sessionId <= 0) return
        try {
            if (sessionId != activeSessionId) {
                releaseEqualizerLocked()
                activeSessionId = sessionId
            }
            lastLevelsMb = emptyList()
            fxLogInfo("player created session=$sessionId")
        } catch (error: Throwable) {
            fxLogWarn("onPlayerCreated failed: ${error.javaClass.simpleName}", error)
        }
    }

    /** 播放器销毁：仅当它是当前活动会话时释放 Equalizer 并清空会话/levels。 */
    @Synchronized
    fun onPlayerReleased(sessionId: Int) {
        if (sessionId <= 0 || sessionId != activeSessionId) return
        try {
            releaseEqualizerLocked()
            activeSessionId = 0
            lastLevelsMb = emptyList()
            fxLogInfo("player released session=$sessionId")
        } catch (error: Throwable) {
            fxLogWarn("onPlayerReleased failed: ${error.javaClass.simpleName}", error)
        }
    }

    /** 引擎卸载：释放 Equalizer，清空会话/levels 与能力探测缓存（幂等）。 */
    @Synchronized
    fun onEngineDetached() {
        try {
            releaseEqualizerLocked()
            activeSessionId = 0
            lastLevelsMb = emptyList()
            cachedProbe = null
            fxLogInfo("engine detached")
        } catch (error: Throwable) {
            fxLogWarn("onEngineDetached failed: ${error.javaClass.simpleName}", error)
        }
    }

    /**
     * 探测设备均衡器能力。成功后可缓存 bands 供后续复用；失败不缓存，
     * 返回 `available=false, bands=[]`。
     */
    @Synchronized
    fun probe(context: Context?): Map<String, Any> {
        return try {
            probeLocked(context)
        } catch (error: Throwable) {
            fxLogWarn("probe failed: ${error.javaClass.simpleName}", error)
            unavailableMap()
        }
    }

    /**
     * 应用配置：能力可用且被 Equalizer 接受返回 true，否则 false。
     * - sessionId>0 时作为目标会话并更新 activeSessionId；
     * - 无活动会话（<=0）时只确保已探测能力并返回可用性，不创建 Equalizer、
     *   不缓存配置；
     * - levelsMb 按 band 索引对齐，缺项按 0、越界 clamp 到 band 范围。
     */
    @Synchronized
    fun apply(
        context: Context?,
        enabled: Boolean,
        levelsMb: List<Int>,
        sessionId: Int = 0,
    ): Boolean {
        try {
            if (sessionId > 0 && sessionId != activeSessionId) {
                releaseEqualizerLocked()
                activeSessionId = sessionId
                lastLevelsMb = emptyList()
            }
            val targetSession = if (sessionId > 0) sessionId else activeSessionId
            if (targetSession <= 0) {
                val available = ensureAvailableLocked(context)
                fxLogInfo("apply skipped (no active session) available=$available")
                return available
            }
            val eq = ensureEqualizerLocked(targetSession)
            if (eq == null) {
                fxLogWarn("apply failed: equalizer unavailable session=$targetSession")
                return false
            }
            val snapshot = snapshotLocked(eq)
            if (snapshot == null) {
                releaseEqualizerLocked()
                fxLogWarn("apply failed: no bands session=$targetSession")
                return false
            }
            val effective = ArrayList<Int>(snapshot.bands.size)
            for (band in snapshot.bands) {
                val requested = levelsMb.getOrNull(band.index) ?: 0
                val clamped = requested.coerceIn(band.minMb, band.maxMb)
                eq.setBandLevel(band.index.toShort(), clamped.toShort())
                effective.add(clamped)
            }
            val status = eq.setEnabled(enabled)
            val accepted = status == AudioEffect.SUCCESS
            lastLevelsMb = effective
            fxLogInfo(
                "apply session=$targetSession enabled=$enabled bands=${effective.size} " +
                    "status=$status accepted=$accepted"
            )
            return accepted
        } catch (error: Throwable) {
            releaseEqualizerLocked()
            fxLogWarn("apply failed: ${error.javaClass.simpleName}", error)
            return false
        }
    }

    /**
     * 开关均衡器：已有 Equalizer 直接 setEnabled；否则在活动会话上 enabled=true
     * 时用最近一次 apply 的 levels（无则全 0）创建并启用。无会话时返回能力
     * 可用性。
     */
    @Synchronized
    fun setEnabled(enabled: Boolean, context: Context? = null): Boolean {
        try {
            val current = equalizer
            if (current != null) {
                val status = current.setEnabled(enabled)
                val ok = status == AudioEffect.SUCCESS
                if (ok) {
                    fxLogInfo("setEnabled session=$activeSessionId enabled=$enabled")
                } else {
                    fxLogWarn("setEnabled session=$activeSessionId enabled=$enabled status=$status")
                }
                return ok
            }
            if (activeSessionId > 0 && enabled) {
                val created = ensureEqualizerLocked(activeSessionId)
                if (created == null) {
                    fxLogWarn("setEnabled failed: equalizer unavailable session=$activeSessionId")
                    return false
                }
                val snapshot = snapshotLocked(created)
                if (snapshot == null) {
                    releaseEqualizerLocked()
                    fxLogWarn("setEnabled failed: no bands session=$activeSessionId")
                    return false
                }
                val effective = ArrayList<Int>(snapshot.bands.size)
                for (band in snapshot.bands) {
                    val requested = lastLevelsMb.getOrNull(band.index) ?: 0
                    val clamped = requested.coerceIn(band.minMb, band.maxMb)
                    created.setBandLevel(band.index.toShort(), clamped.toShort())
                    effective.add(clamped)
                }
                val status = created.setEnabled(true)
                if (status != AudioEffect.SUCCESS) {
                    fxLogWarn("setEnabled create session=$activeSessionId status=$status")
                    releaseEqualizerLocked()
                    return false
                }
                lastLevelsMb = effective
                fxLogInfo("setEnabled created session=$activeSessionId bands=${effective.size}")
                return true
            }
            return ensureAvailableLocked(context)
        } catch (error: Throwable) {
            releaseEqualizerLocked()
            fxLogWarn("setEnabled failed: ${error.javaClass.simpleName}", error)
            return false
        }
    }

    /** 释放当前 Equalizer 并清空 activeSessionId（保留能力/频段缓存，幂等）。 */
    @Synchronized
    fun release() {
        try {
            releaseEqualizerLocked()
            activeSessionId = 0
            lastLevelsMb = emptyList()
            fxLogInfo("released")
        } catch (error: Throwable) {
            fxLogWarn("release failed: ${error.javaClass.simpleName}", error)
        }
    }

    /** `probe` 的降级返回值（供插件层异常兜底复用）。 */
    fun unavailableProbeResult(): Map<String, Any> = unavailableMap()

    private fun probeLocked(context: Context?): Map<String, Any> {
        val cached = cachedProbe
        if (cached != null && cached.bands.isNotEmpty()) {
            return availableMap(cached)
        }
        val current = equalizer
        if (current != null) {
            val snapshot = try {
                readBands(current)
            } catch (error: Throwable) {
                fxLogWarn("probe active equalizer failed: ${error.javaClass.simpleName}", error)
                null
            }
            if (snapshot != null && snapshot.bands.isNotEmpty()) {
                cachedProbe = snapshot
                fxLogInfo("probe active equalizer available bands=${snapshot.bands.size}")
                return availableMap(snapshot)
            }
            return unavailableMap()
        }
        val sessionId = if (activeSessionId > 0) {
            activeSessionId
        } else {
            temporarySessionId(context)
        }
        var temp: Equalizer? = null
        try {
            val created = Equalizer(0, sessionId)
            temp = created
            val snapshot = readBands(created)
            if (snapshot.bands.isEmpty()) {
                fxLogInfo("probe session=$sessionId returned no bands")
                return unavailableMap()
            }
            cachedProbe = snapshot
            fxLogInfo("probe available session=$sessionId bands=${snapshot.bands.size}")
            return availableMap(snapshot)
        } catch (error: Throwable) {
            fxLogWarn("probe failed session=$sessionId: ${error.javaClass.simpleName}", error)
            return unavailableMap()
        } finally {
            val created = temp
            if (created != null) {
                // 临时探测实例立刻释放；活动 Equalizer 实例不在这里碰。
                runCatching { created.release() }
                    .onFailure { error ->
                        fxLogWarn("probe temp release failed: ${error.javaClass.simpleName}", error)
                    }
            }
        }
    }

    private fun ensureAvailableLocked(context: Context?): Boolean {
        if (cachedProbe != null) return true
        val current = equalizer
        if (current != null) {
            return snapshotLocked(current) != null
        }
        val result = probeLocked(context)
        return result["available"] == true
    }

    private fun ensureEqualizerLocked(sessionId: Int): Equalizer? {
        val existing = equalizer
        if (existing != null && equalizerSessionId == sessionId) {
            return existing
        }
        if (existing != null) {
            releaseEqualizerLocked()
        }
        if (sessionId <= 0) return null
        return try {
            val created = Equalizer(0, sessionId)
            val snapshot = try {
                readBands(created)
            } catch (error: Throwable) {
                fxLogWarn("read bands on create failed: ${error.javaClass.simpleName}", error)
                null
            }
            if (snapshot == null || snapshot.bands.isEmpty()) {
                runCatching { created.release() }
                    .onFailure { error ->
                        fxLogWarn(
                            "failed equalizer cleanup failed: ${error.javaClass.simpleName}",
                            error,
                        )
                    }
                return null
            }
            cachedProbe = snapshot
            equalizer = created
            equalizerSessionId = sessionId
            fxLogInfo("equalizer created session=$sessionId bands=${snapshot.bands.size}")
            created
        } catch (error: Throwable) {
            fxLogWarn(
                "equalizer create failed session=$sessionId: ${error.javaClass.simpleName}",
                error,
            )
            null
        }
    }

    private fun snapshotLocked(source: Equalizer): ProbeSnapshot? {
        val cached = cachedProbe
        if (cached != null && cached.bands.isNotEmpty()) return cached
        return try {
            val fresh = readBands(source)
            if (fresh.bands.isEmpty()) {
                null
            } else {
                cachedProbe = fresh
                fresh
            }
        } catch (error: Throwable) {
            fxLogWarn("read bands failed: ${error.javaClass.simpleName}", error)
            null
        }
    }

    private fun releaseEqualizerLocked() {
        val current = equalizer
        equalizer = null
        equalizerSessionId = 0
        if (current != null) {
            try {
                current.release()
            } catch (error: Throwable) {
                fxLogWarn("equalizer release failed: ${error.javaClass.simpleName}", error)
            }
        }
    }

    private fun temporarySessionId(context: Context?): Int {
        return try {
            val audioManager =
                context?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            val id = audioManager?.generateAudioSessionId() ?: 0
            if (id > 0) id else 0
        } catch (error: Throwable) {
            fxLogWarn("temporarySessionId failed: ${error.javaClass.simpleName}", error)
            0
        }
    }

    private fun readBands(source: Equalizer): ProbeSnapshot {
        val rawCount = source.getNumberOfBands().toInt()
        val bandCount = if (rawCount > 0) rawCount else 0
        val range: ShortArray? = source.getBandLevelRange()
        var minMb = if (range != null && range.isNotEmpty()) range[0].toInt() else DEFAULT_MIN_MB
        var maxMb = if (range != null && range.size > 1) range[1].toInt() else DEFAULT_MAX_MB
        if (minMb > maxMb) {
            val swap = minMb
            minMb = maxMb
            maxMb = swap
        }
        val bands = ArrayList<BandInfo>(bandCount)
        for (index in 0 until bandCount) {
            val centerMHz = source.getCenterFreq(index.toShort())
            bands.add(
                BandInfo(
                    index = index,
                    centerHz = centerMHz / 1000.0,
                    minMb = minMb,
                    maxMb = maxMb,
                )
            )
        }
        return ProbeSnapshot(bands)
    }

    private fun availableMap(snapshot: ProbeSnapshot): Map<String, Any> {
        val bands = ArrayList<Map<String, Any>>(snapshot.bands.size)
        for (band in snapshot.bands) {
            val entry = HashMap<String, Any>(4)
            entry["index"] = band.index
            entry["centerHz"] = band.centerHz
            entry["minMb"] = band.minMb
            entry["maxMb"] = band.maxMb
            bands.add(entry)
        }
        val result = HashMap<String, Any>(2)
        result["available"] = true
        result["bands"] = bands
        return result
    }

    private fun unavailableMap(): Map<String, Any> {
        val result = HashMap<String, Any>(2)
        result["available"] = false
        result["bands"] = ArrayList<Map<String, Any>>(0)
        return result
    }
}
