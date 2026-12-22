package com.fqapp.fqapp

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.os.SystemClock
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.OsConstants
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Streaming audio picker for the music library.
 *
 * Launches the system document picker through [DocumentPickerBridge] (so
 * `MainActivity`'s `singleTask` launch mode cannot drop results on OEM ROMs)
 * and streams every picked content URI into `cacheDir/music_pick_stage/` on a
 * single-thread executor. Memory usage is bounded by a fixed 64 KiB buffer;
 * byte-level progress is reported over [EVENT_CHANNEL] and cancellation goes
 * through `cancelImport`.
 */
internal class MusicPickerPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    ActivityAware,
    EventChannel.StreamHandler {

    private class ActivePick(
        val result: MethodChannel.Result,
        val token: String,
    ) {
        var bridgeToken: Int? = null
        val cancelled = AtomicBoolean(false)
        val outcomeReleased = AtomicBoolean(false)

        @Volatile
        var currentInput: InputStream? = null

        @Volatile
        var pendingOutcome: DocumentPickerBridge.Outcome? = null
    }

    private class ActiveLyricsPick(
        val result: MethodChannel.Result,
    ) {
        var bridgeToken: Int? = null
        val cancelled = AtomicBoolean(false)
        val outcomeReleased = AtomicBoolean(false)

        @Volatile
        var currentInput: InputStream? = null

        @Volatile
        var pendingOutcome: DocumentPickerBridge.Outcome? = null
    }

    private class ActiveImagePick(
        val result: MethodChannel.Result,
    ) {
        var bridgeToken: Int? = null
        val cancelled = AtomicBoolean(false)
        val outcomeReleased = AtomicBoolean(false)

        @Volatile
        var currentInput: InputStream? = null

        @Volatile
        var pendingOutcome: DocumentPickerBridge.Outcome? = null
    }

    private class LyricsPickException(
        val code: String,
        message: String,
    ) : Exception(message)

    private class ImagePickException(
        val code: String,
        message: String,
    ) : Exception(message)

    private data class UriMeta(
        val name: String,
        val mime: String,
        val sizeBytes: Long,
    )

    private enum class CopyStatus { SUCCESS, REJECTED, CANCELLED }

    private data class CopyResult(
        val status: CopyStatus,
        val reason: String = "",
        val stagedPath: String = "",
        val copiedBytes: Long = 0L,
        val totalBytes: Long = -1L,
    )

    private lateinit var appContext: Context
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private var activityBinding: ActivityPluginBinding? = null
    private var eventSink: EventChannel.EventSink? = null
    private var engineAttached = false
    // Only touched on the main thread.
    private var activePick: ActivePick? = null
    private var activeLyricsPick: ActiveLyricsPick? = null
    private var activeImagePick: ActiveImagePick? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        engineAttached = true
        appContext = binding.applicationContext
        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)
        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding = null
    }

    override fun onDetachedFromActivity() {
        // An in-flight audio copy or lyrics read does not depend on the
        // Activity, and the picker UI lives in DocumentPickerActivity, so leave
        // activePick and activeLyricsPick running; their method-channel replies
        // are posted back on the main thread.
        activityBinding = null
        // Image picks require a live Activity binding; settle the pending call
        // and release any open stream so the Dart future cannot hang forever.
        val currentImage = activeImagePick
        if (currentImage != null) {
            activeImagePick = null
            currentImage.cancelled.set(true)
            currentImage.currentInput?.let { stream -> runCatching { stream.close() } }
            DocumentPickerBridge.cancel(currentImage.bridgeToken)
            currentImage.bridgeToken = null
            currentImage.pendingOutcome?.let { pending ->
                releaseOutcomeOnce(currentImage, pending)
            }
            if (engineAttached) {
                runCatching {
                    currentImage.result.error("NO_ACTIVITY", "图片选择器尚未就绪", null)
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        engineAttached = false
        val current = activePick
        activePick = null
        if (current != null) {
            current.cancelled.set(true)
            current.currentInput?.let { stream -> runCatching { stream.close() } }
            DocumentPickerBridge.cancel(current.bridgeToken)
            current.bridgeToken = null
            current.pendingOutcome?.let { pending -> releaseOutcomeOnce(current, pending) }
        }
        val currentLyrics = activeLyricsPick
        activeLyricsPick = null
        if (currentLyrics != null) {
            currentLyrics.cancelled.set(true)
            currentLyrics.currentInput?.let { stream -> runCatching { stream.close() } }
            DocumentPickerBridge.cancel(currentLyrics.bridgeToken)
            currentLyrics.bridgeToken = null
            currentLyrics.pendingOutcome?.let { pending ->
                releaseOutcomeOnce(currentLyrics, pending)
            }
        }
        val currentImage = activeImagePick
        activeImagePick = null
        if (currentImage != null) {
            currentImage.cancelled.set(true)
            currentImage.currentInput?.let { stream -> runCatching { stream.close() } }
            DocumentPickerBridge.cancel(currentImage.bridgeToken)
            currentImage.bridgeToken = null
            currentImage.pendingOutcome?.let { pending ->
                releaseOutcomeOnce(currentImage, pending)
            }
        }
        eventChannel.setStreamHandler(null)
        eventSink = null
        methodChannel.setMethodCallHandler(null)
        ioExecutor.shutdownNow()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickAudio" -> pickAudio(call, result)
            "pickLyrics" -> pickLyrics(call, result)
            "pickImage" -> pickImage(call, result)
            "cancelImport" -> cancelImport(call, result)
            "discardStaged" -> discardStaged(call, result)
            "supportedExtensions" -> result.success(SUPPORTED_EXTENSIONS.toList())
            else -> result.notImplemented()
        }
    }

    private fun pickAudio(call: MethodCall, result: MethodChannel.Result) {
        if (activePick != null || activeLyricsPick != null || activeImagePick != null) {
            result.error("PICKER_BUSY", "音频选择器正在使用", null)
            return
        }
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "音频选择器尚未就绪", null)
            return
        }
        val chooserTitle = call.argument<String>("chooserTitle")?.takeIf { it.isNotBlank() }
        // Optional: a caller may supply its own token so it can cancel before
        // the first progress event arrives. Validate it for use in file names.
        val requestedToken = call.argument<String>("token")
            ?.trim()
            ?.takeIf { candidate ->
                candidate.isNotEmpty() &&
                    candidate != "." &&
                    candidate != ".." &&
                    candidate.length <= 80 &&
                    candidate.none { it == '/' || it == '\\' || it.isISOControl() }
            }
        val current = ActivePick(
            result = result,
            token = requestedToken ?: UUID.randomUUID().toString(),
        )
        activePick = current
        runCatching {
            ioExecutor.execute {
                runCatching { sweepStageDir(stageDir()) }
            }
        }
        try {
            current.bridgeToken = DocumentPickerBridge.launch(
                activity = activity,
                intents = DocumentPickerBridge.buildAudioPickerIntents(),
                chooserTitle = chooserTitle,
                grantFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION,
                persistable = false,
            ) { outcome ->
                handleOutcome(current, outcome)
            }
        } catch (error: Exception) {
            current.bridgeToken = null
            if (activePick === current) activePick = null
            result.error("PICKER_UNAVAILABLE", error.message ?: "无法打开音频选择器", null)
        }
    }

    private fun pickLyrics(call: MethodCall, result: MethodChannel.Result) {
        if (activePick != null || activeLyricsPick != null || activeImagePick != null) {
            result.error("PICKER_BUSY", "选择器正在使用", null)
            return
        }
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "歌词选择器尚未就绪", null)
            return
        }
        val chooserTitle = call.argument<String>("chooserTitle")?.takeIf { it.isNotBlank() }
        val current = ActiveLyricsPick(result = result)
        activeLyricsPick = current
        try {
            current.bridgeToken = DocumentPickerBridge.launch(
                activity = activity,
                intents = DocumentPickerBridge.buildLyricsPickerIntents(),
                chooserTitle = chooserTitle,
                grantFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION,
                persistable = false,
            ) { outcome ->
                handleLyricsOutcome(current, outcome)
            }
        } catch (error: Exception) {
            current.bridgeToken = null
            if (activeLyricsPick === current) activeLyricsPick = null
            result.error("PICKER_UNAVAILABLE", error.message ?: "无法打开歌词文件选择器", null)
        }
    }

    private fun pickImage(call: MethodCall, result: MethodChannel.Result) {
        if (activePick != null || activeLyricsPick != null || activeImagePick != null) {
            result.error("PICKER_BUSY", "选择器正在使用", null)
            return
        }
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "图片选择器尚未就绪", null)
            return
        }
        val chooserTitle = call.argument<String>("chooserTitle")?.takeIf { it.isNotBlank() }
        val current = ActiveImagePick(result = result)
        activeImagePick = current
        try {
            current.bridgeToken = DocumentPickerBridge.launch(
                activity = activity,
                intents = DocumentPickerBridge.buildImagePickerIntents(),
                chooserTitle = chooserTitle,
                grantFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION,
                persistable = false,
            ) { outcome ->
                handleImageOutcome(current, outcome)
            }
        } catch (error: Exception) {
            current.bridgeToken = null
            if (activeImagePick === current) activeImagePick = null
            result.error("PICKER_UNAVAILABLE", error.message ?: "无法打开图片选择器", null)
        }
    }

    private fun releaseOutcomeOnce(
        current: ActiveImagePick,
        outcome: DocumentPickerBridge.Outcome,
    ) {
        if (current.outcomeReleased.compareAndSet(false, true)) {
            runCatching { outcome.release() }
        }
    }

    private fun handleImageOutcome(current: ActiveImagePick, outcome: DocumentPickerBridge.Outcome) {
        if (activeImagePick !== current) {
            releaseOutcomeOnce(current, outcome)
            return
        }
        current.bridgeToken = null
        if (outcome.resultCode == DocumentPickerBridge.RESULT_LAUNCH_FAILED) {
            activeImagePick = null
            releaseOutcomeOnce(current, outcome)
            current.result.error("PICKER_UNAVAILABLE", "无法打开图片选择器", null)
            return
        }
        if (outcome.resultCode != Activity.RESULT_OK) {
            activeImagePick = null
            releaseOutcomeOnce(current, outcome)
            current.result.success(null)
            return
        }
        val data = outcome.data
        if (data == null) {
            activeImagePick = null
            releaseOutcomeOnce(current, outcome)
            current.result.success(null)
            return
        }
        val extracted = runCatching { DocumentPickerBridge.extractSingleUri(data) }
        if (extracted.isFailure) {
            activeImagePick = null
            releaseOutcomeOnce(current, outcome)
            current.result.error("READ_FAILED", "无法解析所选图片", null)
            return
        }
        val uri = extracted.getOrNull()
        if (uri == null) {
            activeImagePick = null
            releaseOutcomeOnce(current, outcome)
            current.result.success(null)
            return
        }
        current.pendingOutcome = outcome
        val targetUri: Uri = uri
        try {
            ioExecutor.execute {
                val read = runCatching {
                    try {
                        readImage(current, targetUri)
                    } finally {
                        releaseOutcomeOnce(current, outcome)
                    }
                }
                mainHandler.post {
                    if (activeImagePick !== current) return@post
                    activeImagePick = null
                    if (!engineAttached) return@post
                    read.fold(
                        onSuccess = { payload -> current.result.success(payload) },
                        onFailure = { error ->
                            val code = (error as? ImagePickException)?.code ?: "READ_FAILED"
                            val fallback =
                                if (code == "IMAGE_TOO_LARGE") "图片文件过大" else "无法读取图片文件"
                            current.result.error(code, error.message ?: fallback, null)
                        },
                    )
                }
            }
        } catch (error: Exception) {
            activeImagePick = null
            releaseOutcomeOnce(current, outcome)
            runCatching {
                current.result.error("READ_FAILED", error.message ?: "无法读取图片文件", null)
            }
        }
    }

    private fun readImage(current: ActiveImagePick, uri: Uri): Map<String, Any> {
        if (current.cancelled.get()) {
            throw ImagePickException("READ_FAILED", "图片读取已取消")
        }
        val resolver = appContext.contentResolver
        val name = queryImageName(resolver, uri)
        val opened = try {
            resolver.openInputStream(uri)
        } catch (error: Exception) {
            throw ImagePickException("READ_FAILED", error.message ?: "无法打开图片文件")
        }
        val input = opened ?: throw ImagePickException("READ_FAILED", "无法打开图片文件")
        current.currentInput = input
        try {
            val out = ByteArrayOutputStream()
            val buffer = ByteArray(IMAGE_BUFFER_BYTES)
            var total = 0
            while (true) {
                if (current.cancelled.get()) {
                    throw ImagePickException("READ_FAILED", "图片读取已取消")
                }
                val remaining = MAX_IMAGE_BYTES + 1 - total
                val requested = minOf(buffer.size, remaining)
                val count = input.read(buffer, 0, requested)
                if (count < 0) break
                if (count == 0) continue
                total += count
                if (total > MAX_IMAGE_BYTES) {
                    throw ImagePickException("IMAGE_TOO_LARGE", "图片文件过大")
                }
                out.write(buffer, 0, count)
            }
            return mapOf<String, Any>("name" to name, "bytes" to out.toByteArray())
        } catch (error: ImagePickException) {
            throw error
        } catch (error: Exception) {
            throw ImagePickException("READ_FAILED", error.message ?: "无法读取图片文件")
        } finally {
            if (current.currentInput === input) current.currentInput = null
            runCatching { input.close() }
        }
    }

    private fun releaseOutcomeOnce(
        current: ActiveLyricsPick,
        outcome: DocumentPickerBridge.Outcome,
    ) {
        if (current.outcomeReleased.compareAndSet(false, true)) {
            runCatching { outcome.release() }
        }
    }

    private fun handleLyricsOutcome(current: ActiveLyricsPick, outcome: DocumentPickerBridge.Outcome) {
        if (activeLyricsPick !== current) {
            releaseOutcomeOnce(current, outcome)
            return
        }
        current.bridgeToken = null
        if (outcome.resultCode == DocumentPickerBridge.RESULT_LAUNCH_FAILED) {
            activeLyricsPick = null
            releaseOutcomeOnce(current, outcome)
            current.result.error("PICKER_UNAVAILABLE", "无法打开歌词文件选择器", null)
            return
        }
        if (outcome.resultCode != Activity.RESULT_OK) {
            activeLyricsPick = null
            releaseOutcomeOnce(current, outcome)
            current.result.success(null)
            return
        }
        val data = outcome.data
        if (data == null) {
            activeLyricsPick = null
            releaseOutcomeOnce(current, outcome)
            current.result.success(null)
            return
        }
        val extracted = runCatching { DocumentPickerBridge.extractSingleUri(data) }
        if (extracted.isFailure) {
            activeLyricsPick = null
            releaseOutcomeOnce(current, outcome)
            current.result.error("READ_FAILED", "无法解析所选歌词文件", null)
            return
        }
        val uri = extracted.getOrNull()
        if (uri == null) {
            activeLyricsPick = null
            releaseOutcomeOnce(current, outcome)
            current.result.success(null)
            return
        }
        current.pendingOutcome = outcome
        val targetUri: Uri = uri
        try {
            ioExecutor.execute {
                val read = runCatching {
                    try {
                        readLyrics(current, targetUri)
                    } finally {
                        releaseOutcomeOnce(current, outcome)
                    }
                }
                mainHandler.post {
                    if (activeLyricsPick !== current) return@post
                    activeLyricsPick = null
                    if (!engineAttached) return@post
                    read.fold(
                        onSuccess = { payload -> current.result.success(payload) },
                        onFailure = { error ->
                            val code = (error as? LyricsPickException)?.code ?: "READ_FAILED"
                            val fallback =
                                if (code == "LYRICS_TOO_LARGE") "歌词文件过大" else "无法读取歌词文件"
                            current.result.error(code, error.message ?: fallback, null)
                        },
                    )
                }
            }
        } catch (error: Exception) {
            activeLyricsPick = null
            releaseOutcomeOnce(current, outcome)
            runCatching {
                current.result.error("READ_FAILED", error.message ?: "无法读取歌词文件", null)
            }
        }
    }

    private fun readLyrics(current: ActiveLyricsPick, uri: Uri): Map<String, Any> {
        if (current.cancelled.get()) {
            throw LyricsPickException("READ_FAILED", "歌词读取已取消")
        }
        val resolver = appContext.contentResolver
        val name = queryLyricsName(resolver, uri)
        val opened = try {
            resolver.openInputStream(uri)
        } catch (error: Exception) {
            throw LyricsPickException("READ_FAILED", error.message ?: "无法打开歌词文件")
        }
        val input = opened ?: throw LyricsPickException("READ_FAILED", "无法打开歌词文件")
        current.currentInput = input
        try {
            val out = ByteArrayOutputStream()
            val buffer = ByteArray(LYRICS_BUFFER_BYTES)
            var total = 0
            while (true) {
                if (current.cancelled.get()) {
                    throw LyricsPickException("READ_FAILED", "歌词读取已取消")
                }
                val remaining = MAX_LYRICS_BYTES + 1 - total
                val requested = minOf(buffer.size, remaining)
                val count = input.read(buffer, 0, requested)
                if (count < 0) break
                if (count == 0) continue
                total += count
                if (total > MAX_LYRICS_BYTES) {
                    throw LyricsPickException("LYRICS_TOO_LARGE", "歌词文件过大")
                }
                out.write(buffer, 0, count)
            }
            return mapOf<String, Any>("name" to name, "bytes" to out.toByteArray())
        } catch (error: LyricsPickException) {
            throw error
        } catch (error: Exception) {
            throw LyricsPickException("READ_FAILED", error.message ?: "无法读取歌词文件")
        } finally {
            if (current.currentInput === input) current.currentInput = null
            runCatching { input.close() }
        }
    }

    private fun queryDisplayName(
        resolver: ContentResolver,
        uri: Uri,
        fallback: String,
    ): String {
        var displayName: String? = null
        runCatching {
            resolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex >= 0 && !cursor.isNull(nameIndex)) {
                        displayName = cursor.getString(nameIndex)
                    }
                }
            }
        }
        return sanitizeName(displayName)
            ?: sanitizeName(runCatching { uri.lastPathSegment }.getOrNull())
            ?: fallback
    }

    private fun queryLyricsName(resolver: ContentResolver, uri: Uri): String =
        queryDisplayName(resolver, uri, DEFAULT_LYRICS_NAME)

    private fun queryImageName(resolver: ContentResolver, uri: Uri): String =
        queryDisplayName(resolver, uri, DEFAULT_IMAGE_NAME)

    private fun releaseOutcomeOnce(current: ActivePick, outcome: DocumentPickerBridge.Outcome) {
        if (current.outcomeReleased.compareAndSet(false, true)) {
            runCatching { outcome.release() }
        }
    }

    private fun handleOutcome(current: ActivePick, outcome: DocumentPickerBridge.Outcome) {
        if (activePick !== current) {
            releaseOutcomeOnce(current, outcome)
            return
        }
        current.bridgeToken = null
        if (outcome.resultCode == DocumentPickerBridge.RESULT_LAUNCH_FAILED) {
            activePick = null
            releaseOutcomeOnce(current, outcome)
            current.result.error("PICKER_UNAVAILABLE", "无法打开音频选择器", null)
            return
        }
        val data = outcome.data
        if (outcome.resultCode != Activity.RESULT_OK || data == null) {
            activePick = null
            releaseOutcomeOnce(current, outcome)
            current.result.success(null)
            return
        }
        val uris = DocumentPickerBridge.extractMultipleUris(data)
        if (uris.isEmpty()) {
            activePick = null
            releaseOutcomeOnce(current, outcome)
            current.result.success(null)
            return
        }
        current.pendingOutcome = outcome
        try {
            ioExecutor.execute {
                val copied = runCatching {
                    try {
                        copyAll(current, uris)
                    } finally {
                        releaseOutcomeOnce(current, outcome)
                    }
                }
                mainHandler.post {
                    if (activePick !== current) return@post
                    activePick = null
                    if (!engineAttached) return@post
                    copied.fold(
                        onSuccess = { current.result.success(it) },
                        onFailure = {
                            current.result.error(
                                "IMPORT_FAILED",
                                it.message ?: "导入音频失败",
                                null,
                            )
                        },
                    )
                }
            }
        } catch (error: Exception) {
            activePick = null
            releaseOutcomeOnce(current, outcome)
            runCatching {
                current.result.error("IMPORT_FAILED", error.message ?: "导入音频失败", null)
            }
        }
    }

    private fun cancelImport(call: MethodCall, result: MethodChannel.Result) {
        val token = call.argument<String>("token").orEmpty()
        val current = activePick
        if (current == null || (token.isNotEmpty() && current.token != token)) {
            result.success(false)
            return
        }
        current.cancelled.set(true)
        current.currentInput?.let { stream -> runCatching { stream.close() } }
        result.success(true)
    }

    private fun discardStaged(call: MethodCall, result: MethodChannel.Result) {
        val rawTokens = (call.arguments as? Map<*, *>)?.get("tokens") as? List<*>
        val tokens = HashSet<String>()
        if (rawTokens != null) {
            for (raw in rawTokens) {
                val token = (raw as? String)?.trim() ?: continue
                if (token.isEmpty()) continue
                if (token.contains('/') || token.contains('\\') || token == "." || token == "..") continue
                tokens.add(token)
            }
        }
        if (tokens.isEmpty()) {
            result.success(0)
            return
        }
        try {
            ioExecutor.execute {
                val deleted = runCatching {
                    val entries = stageDir().listFiles()
                    var count = 0
                    if (entries != null) {
                        for (entry in entries) {
                            if (!entry.isFile) continue
                            val name = entry.name
                            if (tokens.any { name.startsWith("$it-") }) {
                                if (runCatching { entry.delete() }.getOrDefault(false)) count++
                            }
                        }
                    }
                    count
                }.getOrDefault(0)
                mainHandler.post { result.success(deleted) }
            }
        } catch (error: Exception) {
            result.success(0)
        }
    }

    private fun copyAll(current: ActivePick, uris: List<Uri>): Map<String, Any?> {
        val resolver = appContext.contentResolver
        val stageDir = stageDir()
        if (!stageDir.exists() && !stageDir.mkdirs() && !stageDir.exists()) {
            throw IOException("无法创建音频暂存目录")
        }
        val token = current.token
        val files = ArrayList<Map<String, Any?>>(uris.size)
        val rejected = ArrayList<Map<String, Any?>>(uris.size)
        val fileCount = uris.size
        var cancelled = false
        var lastSeq = 0
        var lastCopied = 0L
        var lastTotal = -1L
        var hadCopyAttempt = false

        for ((seq, uri) in uris.withIndex()) {
            lastSeq = seq
            if (current.cancelled.get()) {
                cancelled = true
                break
            }
            val meta = queryUriMeta(resolver, uri, seq)

            if (extensionOf(meta.name) !in SUPPORTED_EXTENSION_SET) {
                rejected.add(mapOf("name" to meta.name, "reason" to "unsupported"))
                continue
            }
            val byteLimit = computeByteLimit()
            if (meta.sizeBytes >= 0L && meta.sizeBytes > byteLimit) {
                val reason = if (meta.sizeBytes > MAX_AUDIO_BYTES) "too_large" else "storage"
                rejected.add(mapOf("name" to meta.name, "reason" to reason))
                continue
            }

            val partFile = File(stageDir, "$token-$seq.part")
            val finalFile = File(stageDir, "$token-$seq.audio")
            val copy = copyOneFile(
                current = current,
                uri = uri,
                partFile = partFile,
                finalFile = finalFile,
                seq = seq,
                fileCount = fileCount,
                byteLimit = byteLimit,
                knownSizeBytes = meta.sizeBytes,
            )
            hadCopyAttempt = true
            lastCopied = copy.copiedBytes
            lastTotal = copy.totalBytes
            when (copy.status) {
                CopyStatus.SUCCESS -> {
                    files.add(
                        mapOf(
                            "token" to token,
                            "seq" to seq,
                            "name" to meta.name,
                            "mime" to meta.mime,
                            "stagedPath" to copy.stagedPath,
                            "sizeBytes" to copy.copiedBytes,
                        ),
                    )
                    emitProgressEvent(
                        token, seq, copy.copiedBytes, copy.totalBytes, seq, fileCount, done = true,
                    )
                }

                CopyStatus.REJECTED -> {
                    rejected.add(mapOf("name" to meta.name, "reason" to copy.reason))
                    emitProgressEvent(
                        token, seq, copy.copiedBytes, copy.totalBytes, seq, fileCount, done = true,
                    )
                }

                CopyStatus.CANCELLED -> {
                    emitProgressEvent(
                        token, seq, copy.copiedBytes, copy.totalBytes, seq, fileCount, done = true,
                    )
                    cancelled = true
                }
            }
            if (cancelled) break
        }
        // Final event signaling that the whole copy operation finished.
        // Reuse the last copy attempt's metrics so the terminal event does not
        // reset progress when the trailing entries were rejected.
        emitProgressEvent(
            token = token,
            seq = lastSeq,
            copiedBytes = if (hadCopyAttempt) lastCopied else 0L,
            totalBytes = if (hadCopyAttempt) lastTotal else -1L,
            fileIndex = fileCount,
            fileCount = fileCount,
            done = true,
        )
        return mapOf(
            "files" to files,
            "rejected" to rejected,
            "cancelled" to cancelled,
        )
    }

    private fun copyOneFile(
        current: ActivePick,
        uri: Uri,
        partFile: File,
        finalFile: File,
        seq: Int,
        fileCount: Int,
        byteLimit: Long,
        knownSizeBytes: Long,
    ): CopyResult {
        val resolver = appContext.contentResolver
        val total = if (knownSizeBytes >= 0L) knownSizeBytes else -1L
        var copied = 0L
        var lastEmittedBytes = 0L
        var lastEmitMs = 0L
        var input: InputStream? = null
        var output: FileOutputStream? = null
        var success = false
        runCatching { if (partFile.exists()) partFile.delete() }
        try {
            if (current.cancelled.get()) {
                return CopyResult(CopyStatus.CANCELLED, totalBytes = total)
            }
            val stream = resolver.openInputStream(uri)
                ?: return CopyResult(CopyStatus.REJECTED, reason = "read_failed", totalBytes = total)
            input = stream
            current.currentInput = stream
            val out = FileOutputStream(partFile)
            output = out
            val buffer = ByteArray(BUFFER_BYTES)
            while (true) {
                if (current.cancelled.get()) {
                    return CopyResult(CopyStatus.CANCELLED, copiedBytes = copied, totalBytes = total)
                }
                val count = stream.read(buffer)
                if (count < 0) break
                if (count == 0) continue
                copied += count
                if (copied > byteLimit) {
                    val reason = if (copied > MAX_AUDIO_BYTES) "too_large" else "storage"
                    return CopyResult(
                        CopyStatus.REJECTED,
                        reason = reason,
                        copiedBytes = copied,
                        totalBytes = total,
                    )
                }
                out.write(buffer, 0, count)
                val now = SystemClock.elapsedRealtime()
                if (copied - lastEmittedBytes >= PROGRESS_BYTES_STEP ||
                    now - lastEmitMs >= PROGRESS_TIME_STEP_MS
                ) {
                    lastEmittedBytes = copied
                    lastEmitMs = now
                    emitProgressEvent(
                        token = current.token,
                        seq = seq,
                        copiedBytes = copied,
                        totalBytes = total,
                        fileIndex = seq,
                        fileCount = fileCount,
                        done = false,
                    )
                }
            }
            if (current.cancelled.get()) {
                return CopyResult(CopyStatus.CANCELLED, copiedBytes = copied, totalBytes = total)
            }
            out.flush()
            out.fd.sync()
            runCatching { out.close() }
            output = null
            runCatching { stream.close() }
            input = null
            current.currentInput = null
            if (current.cancelled.get()) {
                return CopyResult(CopyStatus.CANCELLED, copiedBytes = copied, totalBytes = total)
            }
            if (finalFile.exists()) runCatching { finalFile.delete() }
            if (!partFile.renameTo(finalFile)) {
                return CopyResult(
                    CopyStatus.REJECTED,
                    reason = "storage",
                    copiedBytes = copied,
                    totalBytes = total,
                )
            }
            success = true
            return CopyResult(
                status = CopyStatus.SUCCESS,
                stagedPath = finalFile.absolutePath,
                copiedBytes = copied,
                totalBytes = total,
            )
        } catch (error: IOException) {
            return copyFailureResult(current, copied, total, failureReason(error))
        } catch (error: Exception) {
            return copyFailureResult(current, copied, total, failureReason(error))
        } finally {
            current.currentInput = null
            runCatching { output?.close() }
            runCatching { input?.close() }
            if (!success) {
                runCatching { if (partFile.exists()) partFile.delete() }
                runCatching { if (finalFile.exists()) finalFile.delete() }
            }
        }
    }

    private fun copyFailureResult(
        current: ActivePick,
        copied: Long,
        total: Long,
        reason: String = "read_failed",
    ): CopyResult =
        if (current.cancelled.get()) {
            CopyResult(CopyStatus.CANCELLED, copiedBytes = copied, totalBytes = total)
        } else {
            CopyResult(CopyStatus.REJECTED, reason = reason, copiedBytes = copied, totalBytes = total)
        }

    private fun failureReason(error: Throwable): String =
        if (isStorageFailure(error)) "storage" else "read_failed"

    private fun isStorageFailure(error: Throwable): Boolean {
        var cause: Throwable? = error
        var depth = 0
        while (cause != null && depth < 8) {
            if (cause is ErrnoException) {
                val errno = cause.errno
                if (errno == OsConstants.ENOSPC ||
                    errno == OsConstants.EDQUOT ||
                    errno == OsConstants.EROFS ||
                    errno == OsConstants.EFBIG
                ) {
                    return true
                }
            }
            val message = cause.message?.lowercase().orEmpty()
            if (message.contains("enospc") ||
                message.contains("no space") ||
                message.contains("disk full") ||
                message.contains("quota")
            ) {
                return true
            }
            cause = cause.cause
            depth++
        }
        return false
    }

    private fun queryUriMeta(resolver: ContentResolver, uri: Uri, seq: Int): UriMeta {
        var displayName: String? = null
        var sizeBytes = -1L
        runCatching {
            resolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex >= 0 && !cursor.isNull(nameIndex)) {
                        displayName = cursor.getString(nameIndex)
                    }
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                        val queriedSize = cursor.getLong(sizeIndex)
                        if (queriedSize >= 0L) sizeBytes = queriedSize
                    }
                }
            }
        }
        val name = sanitizeName(displayName)
            ?: sanitizeName(runCatching { uri.lastPathSegment }.getOrNull())
            ?: "audio_$seq"
        val mime = runCatching { resolver.getType(uri) }.getOrNull().orEmpty()
        return UriMeta(name = name, mime = mime, sizeBytes = sizeBytes)
    }

    private fun sanitizeName(raw: String?): String? {
        if (raw == null) return null
        val cleaned = raw.filterNot { it.isISOControl() }.trim()
        if (cleaned.isEmpty()) return null
        if (cleaned.length <= MAX_NAME_LENGTH) return cleaned
        val dot = cleaned.lastIndexOf('.')
        if (dot <= 0 || dot >= cleaned.length - 1) return cleaned.take(MAX_NAME_LENGTH)
        val extension = cleaned.substring(dot)
        // Preserve the extension when truncating so a long display name still
        // passes the supported-format check and keeps its suffix in the library.
        if (extension.length >= MAX_NAME_LENGTH) return cleaned.take(MAX_NAME_LENGTH)
        val stem = cleaned.substring(0, dot).take(MAX_NAME_LENGTH - extension.length).trimEnd()
        return if (stem.isEmpty()) cleaned.take(MAX_NAME_LENGTH) else stem + extension
    }

    private fun extensionOf(name: String): String =
        name.substringAfterLast('.', "").lowercase().trimStart('.')

    private fun computeByteLimit(): Long {
        val available = runCatching {
            StatFs(appContext.cacheDir.absolutePath).availableBytes
        }.getOrNull()
        val storageLimit = if (available != null && available >= 0L) {
            (available * 95L) / 100L
        } else {
            MAX_AUDIO_BYTES
        }
        return minOf(MAX_AUDIO_BYTES, storageLimit)
    }

    private fun stageDir(): File = File(appContext.cacheDir, STAGE_DIR_NAME)

    private fun sweepStageDir(stageDir: File) {
        val cutoff = System.currentTimeMillis() - STAGE_TTL_MS
        val entries = runCatching { stageDir.listFiles() }.getOrNull() ?: return
        for (entry in entries) {
            if (entry.isFile && entry.lastModified() < cutoff) {
                runCatching { entry.delete() }
            }
        }
    }

    private fun emitProgressEvent(
        token: String,
        seq: Int,
        copiedBytes: Long,
        totalBytes: Long,
        fileIndex: Int,
        fileCount: Int,
        done: Boolean,
    ) {
        val payload = HashMap<String, Any?>()
        payload["token"] = token
        payload["seq"] = seq
        payload["copiedBytes"] = copiedBytes
        payload["totalBytes"] = totalBytes
        payload["fileIndex"] = fileIndex
        payload["fileCount"] = fileCount
        payload["done"] = done
        mainHandler.post {
            val sink = eventSink ?: return@post
            runCatching { sink.success(payload) }
        }
    }

    private companion object {
        const val METHOD_CHANNEL = "fqapp/music_library"
        const val EVENT_CHANNEL = "fqapp/music_library/import_progress"
        const val STAGE_DIR_NAME = "music_pick_stage"
        const val STAGE_TTL_MS = 24L * 60L * 60L * 1000L
        const val MAX_AUDIO_BYTES = 4L * 1024L * 1024L * 1024L
        const val BUFFER_BYTES = 64 * 1024
        const val PROGRESS_BYTES_STEP = 256L * 1024L
        const val PROGRESS_TIME_STEP_MS = 100L
        const val MAX_NAME_LENGTH = 240
        const val MAX_LYRICS_BYTES = 512 * 1024
        const val LYRICS_BUFFER_BYTES = 8 * 1024
        const val DEFAULT_LYRICS_NAME = "lyrics.lrc"
        const val MAX_IMAGE_BYTES = 8 * 1024 * 1024
        const val IMAGE_BUFFER_BYTES = 64 * 1024
        const val DEFAULT_IMAGE_NAME = "image.jpg"
        val SUPPORTED_EXTENSIONS = listOf(
            "mp3",
            "flac",
            "m4a",
            "mp4",
            "m4b",
            "aac",
            "ogg",
            "oga",
            "opus",
            "wav",
        )
        val SUPPORTED_EXTENSION_SET = SUPPORTED_EXTENSIONS.toSet()
    }
}
