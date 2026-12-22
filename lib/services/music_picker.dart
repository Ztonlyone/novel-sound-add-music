import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'music_formats.dart';

const String _musicLibraryChannel = 'fqapp/music_library';
const String _musicImportProgressChannel =
    'fqapp/music_library/import_progress';

/// UTF-8 byte ceiling shared with `LrcParser.maxFileBytes`.
const int _maxLyricsBytes = 512 * 1024;

/// Maximum byte size of a picked background image (8 MiB).
const int kMaxMusicImageBytes = 8 * 1024 * 1024;

/// One audio file copied by the platform picker into an app-private staging
/// path, ready to be handed to `MusicLibraryStore.importSources`.
@immutable
class MusicPickedFile {
  const MusicPickedFile({
    required this.token,
    required this.name,
    required this.stagedPath,
    required this.sizeBytes,
    this.mime = '',
  });

  /// Token shared by every file staged in one pick session; empty for non
  /// Android pickers whose files live at their original path.
  final String token;
  final String name;
  final String stagedPath;
  final int sizeBytes;
  final String mime;
}

/// A picked file rejected before it reached the library.
@immutable
class MusicRejectedFile {
  const MusicRejectedFile({required this.name, required this.reason});

  final String name;

  /// One of `unsupported`, `too_large`, `storage`, `read_failed`.
  final String reason;
}

/// A picked lyrics text file (raw bytes, at most 512 KiB).
@immutable
class MusicLyricsPick {
  const MusicLyricsPick({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

/// A picked background image file (raw bytes, at most 8 MiB).
@immutable
class MusicImagePick {
  const MusicImagePick({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

/// Result of one [MusicPicker.pickAudio] call.
@immutable
class MusicPickOutcome {
  const MusicPickOutcome({
    this.files = const <MusicPickedFile>[],
    this.rejected = const <MusicRejectedFile>[],
    this.cancelled = false,
  });

  final List<MusicPickedFile> files;
  final List<MusicRejectedFile> rejected;
  final bool cancelled;
}

enum MusicImportStage { idle, picking, copying, importing, done }

/// Snapshot of the import pipeline used to drive the progress bar.
@immutable
class MusicImportProgress {
  const MusicImportProgress({
    this.copiedBytes = 0,
    this.totalBytes = 0,
    this.done = 0,
    this.total = 0,
    this.stage = MusicImportStage.idle,
  });

  final int copiedBytes;
  final int totalBytes;
  final int done;
  final int total;
  final MusicImportStage stage;

  /// Byte fraction in 0..1, or `done / total` for the [MusicImportStage.importing]
  /// phase when no byte total is known; `null` when indeterminate.
  double? get fraction {
    if (totalBytes > 0) {
      return (copiedBytes / totalBytes).clamp(0.0, 1.0).toDouble();
    }
    if (stage == MusicImportStage.importing && total > 0) {
      return (done / total).clamp(0.0, 1.0).toDouble();
    }
    return null;
  }
}

/// Platform-abstracted audio picker + import progress source.
abstract class MusicPicker {
  /// Picks audio files. Returns an outcome with `cancelled: true` when the
  /// user dismisses the chooser.
  Future<MusicPickOutcome> pickAudio({String? chooserTitle});

  /// Picks one lyrics text file (.lrc/.txt). Returns null when the user
  /// cancels. Failures throw [PlatformException] with code
  /// `LYRICS_TOO_LARGE` / `READ_FAILED` / `PICKER_BUSY` / `NO_ACTIVITY` /
  /// `PICKER_UNAVAILABLE`.
  Future<MusicLyricsPick?> pickLyrics({String? chooserTitle});

  /// Broadcast progress events emitted while the picker copies/stages files.
  Stream<MusicImportProgress> get progress;

  /// Requests cancellation of an in-flight native copy, if any.
  Future<void> cancelCurrent();

  /// Deletes native staging files once the Dart store is done with them.
  /// Implementations must never delete files outside their own staging area.
  Future<void> discardStaged(Iterable<MusicPickedFile> files);

  /// Test hook to override [forPlatform] without mutating platform channels.
  @visibleForTesting
  static MusicPicker? debugForPlatformOverride;

  /// Android uses the native `MusicPickerPlugin` channel; all other platforms
  /// fall back to `file_selector`.
  static MusicPicker forPlatform({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) {
    final override = debugForPlatformOverride;
    if (override != null) return override;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return AndroidMusicPicker(
        methodChannel: methodChannel,
        eventChannel: eventChannel,
      );
    }
    return FileSelectorMusicPicker();
  }
}

/// Platform-abstracted background image picker.
abstract class MusicImagePicker {
  /// Picks one image file (jpg/jpeg/png/webp). Returns null when the user
  /// cancels. Failures throw [PlatformException] with code
  /// `IMAGE_TOO_LARGE` / `READ_FAILED` / `PICKER_BUSY` / `NO_ACTIVITY` /
  /// `PICKER_UNAVAILABLE`.
  Future<MusicImagePick?> pickImage({String? chooserTitle});

  /// Test hook to override [forPlatform] without mutating platform channels.
  @visibleForTesting
  static MusicImagePicker? debugForPlatformOverride;

  /// Android uses the native `MusicPickerPlugin` channel; all other platforms
  /// fall back to `file_selector`.
  static MusicImagePicker forPlatform({MethodChannel? methodChannel}) {
    final override = debugForPlatformOverride;
    if (override != null) return override;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return AndroidMusicImagePicker(methodChannel: methodChannel);
    }
    return FileSelectorMusicImagePicker();
  }
}

/// Merges the native copy phase (weighted 0–60%) and the Dart store import
/// phase (weighted 60–100%) into a single [MusicImportProgress] snapshot.
///
/// [copy] is the latest progress from [MusicPicker.progress] and [store] is
/// the latest `importSources` progress, or null while the picker is still
/// copying. The returned [MusicImportProgress.fraction] is the combined
/// weighted fraction, or null while indeterminate.
MusicImportProgress mergeImportProgress({
  required MusicImportProgress copy,
  MusicImportProgress? store,
}) {
  const scale = 10000;
  const copyWeight = 0.6;
  const storeWeight = 0.4;
  final copyStage = copy.stage == MusicImportStage.idle
      ? MusicImportStage.copying
      : copy.stage;
  if (store == null) {
    double? phase;
    if (copyStage == MusicImportStage.done) {
      phase = 1.0;
    } else if (copy.total > 0 && copy.totalBytes > 0) {
      // 多文件原生复制：以已完成的“文件数”为基准，再叠加当前文件内的字节比例，
      // 避免切到下一个文件时进度条从 60% 突然回到 0%。
      final done = copy.done.clamp(0, copy.total);
      final within = (copy.copiedBytes / copy.totalBytes)
          .clamp(0.0, 1.0)
          .toDouble();
      phase = ((done + within) / copy.total).clamp(0.0, 1.0).toDouble();
    } else {
      phase = copy.fraction;
    }
    if (phase == null) {
      return MusicImportProgress(
        done: copy.done,
        total: copy.total,
        stage: copyStage,
      );
    }
    final scaled = (phase.clamp(0.0, 1.0) * copyWeight * scale).round();
    return MusicImportProgress(
      copiedBytes: scaled,
      totalBytes: scale,
      done: copy.done,
      total: copy.total,
      stage: copyStage,
    );
  }
  final storeStage = store.stage == MusicImportStage.idle
      ? MusicImportStage.importing
      : store.stage;
  if (storeStage == MusicImportStage.done) {
    return MusicImportProgress(
      copiedBytes: scale,
      totalBytes: scale,
      done: store.done,
      total: store.total,
      stage: MusicImportStage.done,
    );
  }
  final double? phase;
  if (storeStage == MusicImportStage.importing && store.total > 0) {
    if (store.done >= store.total) {
      phase = 1.0;
    } else {
      final done = store.done.clamp(0, store.total);
      final within = store.totalBytes > 0
          ? (store.copiedBytes / store.totalBytes).clamp(0.0, 1.0).toDouble()
          : 0.0;
      phase = ((done + within) / store.total).clamp(0.0, 1.0).toDouble();
    }
  } else {
    phase = store.fraction;
  }
  if (phase == null) {
    return MusicImportProgress(
      done: store.done,
      total: store.total,
      stage: storeStage,
    );
  }
  final scaled = ((copyWeight + phase.clamp(0.0, 1.0) * storeWeight) * scale)
      .round();
  return MusicImportProgress(
    copiedBytes: scaled,
    totalBytes: scale,
    done: store.done,
    total: store.total,
    stage: storeStage,
  );
}

/// Native Android picker backed by `fqapp/music_library` and
/// `fqapp/music_library/import_progress`.
class AndroidMusicPicker implements MusicPicker {
  AndroidMusicPicker({MethodChannel? methodChannel, EventChannel? eventChannel})
    : _method = methodChannel ?? const MethodChannel(_musicLibraryChannel),
      _events = eventChannel ?? const EventChannel(_musicImportProgressChannel);

  final MethodChannel _method;
  final EventChannel _events;

  static int _tokenSequence = 0;

  StreamController<MusicImportProgress>? _progressController;
  StreamSubscription<dynamic>? _eventSubscription;
  String? _activeToken;

  StreamController<MusicImportProgress> _ensureProgressController() {
    return _progressController ??=
        StreamController<MusicImportProgress>.broadcast(
          onListen: _startEventSubscription,
          onCancel: _stopEventSubscription,
        );
  }

  @override
  Stream<MusicImportProgress> get progress =>
      _ensureProgressController().stream;

  void _startEventSubscription() {
    if (_eventSubscription != null) return;
    _eventSubscription = _events.receiveBroadcastStream().listen(
      _handleEvent,
      onError: _handleEventError,
    );
  }

  void _stopEventSubscription() {
    final subscription = _eventSubscription;
    _eventSubscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel().catchError((Object _) {}));
    }
  }

  void _handleEventError(Object error) {
    // Event stream errors (e.g. missing plugin in tests) must not tear down
    // the picker; [pickAudio] reports the failure to the page instead.
  }

  void _handleEvent(dynamic raw) {
    if (raw is! Map) return;
    final copied = _asInt(raw['copiedBytes']);
    final totalRaw = _asInt(raw['totalBytes'], fallback: -1);
    final fileIndex = _asInt(raw['fileIndex']);
    final fileCount = _asInt(raw['fileCount']);
    final done = raw['done'] == true;
    final progress = MusicImportProgress(
      copiedBytes: copied < 0 ? 0 : copied,
      totalBytes: totalRaw < 0 ? 0 : totalRaw,
      done: fileIndex,
      total: fileCount,
      stage: done ? MusicImportStage.importing : MusicImportStage.copying,
    );
    final controller = _progressController;
    if (controller != null && !controller.isClosed) {
      controller.add(progress);
    }
  }

  @override
  Future<MusicPickOutcome> pickAudio({String? chooserTitle}) async {
    // Generate the session token client-side so cancelCurrent() can cancel an
    // in-flight copy before native has returned any progress event.
    final token =
        'm${DateTime.now().microsecondsSinceEpoch}-${_tokenSequence++}';
    _activeToken = token;
    try {
      final dynamic raw = await _method.invokeMethod<dynamic>(
        'pickAudio',
        <String, dynamic>{'chooserTitle': chooserTitle, 'token': token},
      );
      if (raw == null) {
        return const MusicPickOutcome(cancelled: true);
      }
      if (raw is! Map) {
        return const MusicPickOutcome(cancelled: true);
      }
      final files = <MusicPickedFile>[];
      final rawFiles = raw['files'];
      if (rawFiles is List) {
        for (final item in rawFiles) {
          if (item is! Map) continue;
          final fileToken = item['token']?.toString() ?? '';
          final name = item['name']?.toString() ?? '';
          final stagedPath = item['stagedPath']?.toString() ?? '';
          final sizeBytes = _asInt(item['sizeBytes']);
          final mime = item['mime']?.toString() ?? '';
          files.add(
            MusicPickedFile(
              token: fileToken,
              name: name,
              stagedPath: stagedPath,
              sizeBytes: sizeBytes < 0 ? 0 : sizeBytes,
              mime: mime,
            ),
          );
        }
      }
      final rejected = <MusicRejectedFile>[];
      final rawRejected = raw['rejected'];
      if (rawRejected is List) {
        for (final item in rawRejected) {
          if (item is! Map) continue;
          rejected.add(
            MusicRejectedFile(
              name: item['name']?.toString() ?? '',
              reason: item['reason']?.toString() ?? 'read_failed',
            ),
          );
        }
      }
      return MusicPickOutcome(
        files: List<MusicPickedFile>.unmodifiable(files),
        rejected: List<MusicRejectedFile>.unmodifiable(rejected),
        cancelled: raw['cancelled'] == true,
      );
    } finally {
      if (_activeToken == token) _activeToken = null;
    }
  }

  @override
  Future<MusicLyricsPick?> pickLyrics({String? chooserTitle}) async {
    final dynamic raw = await _method.invokeMethod<dynamic>(
      'pickLyrics',
      <String, dynamic>{'chooserTitle': chooserTitle},
    );
    if (raw is! Map) return null;
    final rawName = raw['name'];
    final name = rawName is String && rawName.trim().isNotEmpty
        ? rawName
        : 'lyrics.lrc';
    return MusicLyricsPick(name: name, bytes: _asUint8List(raw['bytes']));
  }

  @override
  Future<void> cancelCurrent() async {
    final token = _activeToken;
    if (token == null) return;
    try {
      await _method.invokeMethod<dynamic>('cancelImport', <String, dynamic>{
        'token': token,
      });
    } catch (_) {
      // Cancellation is best effort; the pickAudio future still resolves the
      // final outcome for the page.
    }
  }

  @override
  Future<void> discardStaged(Iterable<MusicPickedFile> files) async {
    final seen = <String>{};
    final tokens = <String>[
      for (final file in files)
        if (file.token.isNotEmpty && seen.add(file.token)) file.token,
    ];
    if (tokens.isEmpty) return;
    try {
      await _method.invokeMethod<dynamic>('discardStaged', <String, dynamic>{
        'tokens': List<String>.unmodifiable(tokens),
      });
    } catch (_) {
      // Staging cleanup is best effort and must never fail the import flow.
    }
  }
}

/// Native Android image picker backed by `fqapp/music_library`.
class AndroidMusicImagePicker implements MusicImagePicker {
  AndroidMusicImagePicker({MethodChannel? methodChannel})
    : _method = methodChannel ?? const MethodChannel(_musicLibraryChannel);

  final MethodChannel _method;

  @override
  Future<MusicImagePick?> pickImage({String? chooserTitle}) async {
    final dynamic raw = await _method.invokeMethod<dynamic>(
      'pickImage',
      <String, dynamic>{'chooserTitle': chooserTitle},
    );
    if (raw is! Map) return null;
    final rawName = raw['name'];
    final name = rawName is String && rawName.trim().isNotEmpty
        ? rawName
        : 'image.jpg';
    final bytes = _asUint8List(raw['bytes']);
    if (bytes.isEmpty) {
      throw PlatformException(code: 'READ_FAILED', message: '图片内容为空');
    }
    return MusicImagePick(name: name, bytes: bytes);
  }
}

/// Non-Android image picker backed by the `file_selector` plugin.
class FileSelectorMusicImagePicker implements MusicImagePicker {
  FileSelectorMusicImagePicker();

  @override
  Future<MusicImagePick?> pickImage({String? chooserTitle}) async {
    final title = chooserTitle != null && chooserTitle.trim().isNotEmpty
        ? chooserTitle
        : null;
    final picked = await _openImageFile(title);
    if (picked == null) return null;
    final name = picked.name.isNotEmpty ? picked.name : 'image.jpg';
    try {
      final length = await picked.length();
      if (length > kMaxMusicImageBytes) {
        throw PlatformException(
          code: 'IMAGE_TOO_LARGE',
          message: '图片超过 8 MiB 上限',
        );
      }
      final bytes = await picked.readAsBytes();
      if (bytes.length > kMaxMusicImageBytes) {
        throw PlatformException(
          code: 'IMAGE_TOO_LARGE',
          message: '图片超过 8 MiB 上限',
        );
      }
      if (bytes.isEmpty) {
        throw PlatformException(code: 'READ_FAILED', message: '图片内容为空');
      }
      return MusicImagePick(name: name, bytes: bytes);
    } on PlatformException catch (error) {
      if (error.code == 'IMAGE_TOO_LARGE' || error.code == 'READ_FAILED') {
        rethrow;
      }
      throw PlatformException(
        code: 'READ_FAILED',
        message: error.message ?? error.toString(),
      );
    } catch (error) {
      throw PlatformException(code: 'READ_FAILED', message: error.toString());
    }
  }

  Future<XFile?> _openImageFile(String? title) async {
    try {
      return await openFile(
        acceptedTypeGroups: <XTypeGroup>[
          XTypeGroup(
            label: title ?? 'Image',
            extensions: const <String>['jpg', 'jpeg', 'png', 'webp'],
            // file_selector_ios requires uniformTypeIdentifiers and throws
            // ArgumentError without them.
            uniformTypeIdentifiers: const <String>['public.image'],
          ),
        ],
        confirmButtonText: title,
      );
    } on PlatformException catch (error) {
      throw PlatformException(
        code: 'READ_FAILED',
        message: error.message ?? error.toString(),
      );
    } catch (error) {
      throw PlatformException(code: 'READ_FAILED', message: error.toString());
    }
  }
}

/// Non-Android picker backed by the `file_selector` plugin. Picked files are
/// referenced in place; nothing is ever deleted.
class FileSelectorMusicPicker implements MusicPicker {
  FileSelectorMusicPicker();

  StreamController<MusicImportProgress>? _progressController;

  StreamController<MusicImportProgress> _ensureProgressController() {
    return _progressController ??=
        StreamController<MusicImportProgress>.broadcast();
  }

  @override
  Stream<MusicImportProgress> get progress =>
      _ensureProgressController().stream;

  @override
  Future<MusicPickOutcome> pickAudio({String? chooserTitle}) async {
    final label = (chooserTitle != null && chooserTitle.trim().isNotEmpty)
        ? chooserTitle
        : '音频';
    // 选择器过滤用原始扩展名（保留 oga），落盘时才走 canonicalAudioExtension。
    final extensions = kSupportedAudioExtensions.toList(growable: false);
    final picked = await openFiles(
      acceptedTypeGroups: <XTypeGroup>[
        XTypeGroup(
          label: label,
          extensions: extensions,
          mimeTypes: const <String>['audio/*'],
          uniformTypeIdentifiers: const <String>['public.audio'],
        ),
      ],
      confirmButtonText: chooserTitle,
    );
    if (picked.isEmpty) {
      return const MusicPickOutcome(cancelled: true);
    }
    final files = <MusicPickedFile>[];
    final rejected = <MusicRejectedFile>[];
    final controller = _ensureProgressController();
    final total = picked.length;
    for (var i = 0; i < picked.length; i++) {
      final xfile = picked[i];
      final name = xfile.name;
      if (!isSupportedAudioName(name)) {
        rejected.add(MusicRejectedFile(name: name, reason: 'unsupported'));
      } else {
        var sizeBytes = 0;
        try {
          final file = File(xfile.path);
          if (await file.exists()) sizeBytes = await file.length();
        } catch (_) {
          sizeBytes = 0;
        }
        files.add(
          MusicPickedFile(
            token: '',
            name: name,
            stagedPath: xfile.path,
            sizeBytes: sizeBytes,
          ),
        );
      }
      controller.add(
        MusicImportProgress(
          done: i + 1,
          total: total,
          stage: MusicImportStage.importing,
        ),
      );
    }
    return MusicPickOutcome(
      files: List<MusicPickedFile>.unmodifiable(files),
      rejected: List<MusicRejectedFile>.unmodifiable(rejected),
      cancelled: false,
    );
  }

  @override
  Future<MusicLyricsPick?> pickLyrics({String? chooserTitle}) async {
    final title = chooserTitle != null && chooserTitle.trim().isNotEmpty
        ? chooserTitle
        : null;
    final picked = await _openLyricsFile(title);
    if (picked == null) return null;
    final name = picked.name.isNotEmpty ? picked.name : 'lyrics.lrc';
    try {
      final length = await picked.length();
      if (length > _maxLyricsBytes) {
        throw PlatformException(
          code: 'LYRICS_TOO_LARGE',
          message: '歌词文件超过 512 KiB 上限',
        );
      }
      final bytes = await picked.readAsBytes();
      if (bytes.length > _maxLyricsBytes) {
        throw PlatformException(
          code: 'LYRICS_TOO_LARGE',
          message: '歌词文件超过 512 KiB 上限',
        );
      }
      return MusicLyricsPick(name: name, bytes: bytes);
    } on PlatformException catch (error) {
      if (error.code == 'LYRICS_TOO_LARGE') rethrow;
      throw PlatformException(
        code: 'READ_FAILED',
        message: error.message ?? error.toString(),
      );
    } catch (error) {
      throw PlatformException(code: 'READ_FAILED', message: error.toString());
    }
  }

  Future<XFile?> _openLyricsFile(String? title) async {
    try {
      return await openFile(
        acceptedTypeGroups: <XTypeGroup>[
          XTypeGroup(
            label: title ?? 'Lyrics',
            extensions: const <String>['lrc', 'txt'],
            // file_selector_ios requires uniformTypeIdentifiers and throws
            // ArgumentError without them.
            uniformTypeIdentifiers: const <String>['public.plain-text'],
          ),
        ],
        confirmButtonText: title,
      );
    } on PlatformException catch (error) {
      // openFile failures share the READ_FAILED surface so callers only need
      // to special-case LYRICS_TOO_LARGE.
      throw PlatformException(
        code: 'READ_FAILED',
        message: error.message ?? error.toString(),
      );
    } catch (error) {
      throw PlatformException(code: 'READ_FAILED', message: error.toString());
    }
  }

  @override
  Future<void> cancelCurrent() async {}

  @override
  Future<void> discardStaged(Iterable<MusicPickedFile> files) async {
    // Never delete user-chosen files on non-Android platforms.
  }
}

int _asInt(Object? value, {int fallback = 0}) {
  if (value is num && value.isFinite) return value.toInt();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}

/// Normalizes a platform `bytes` payload into a fresh [Uint8List]. Accepts
/// `Uint8List`, `ByteData` and plain byte lists; anything malformed yields an
/// empty byte list.
Uint8List _asUint8List(Object? value) {
  if (value is Uint8List) return Uint8List.fromList(value);
  if (value is ByteData) {
    return Uint8List.fromList(
      value.buffer.asUint8List(value.offsetInBytes, value.lengthInBytes),
    );
  }
  if (value is List) {
    final bytes = Uint8List(value.length);
    for (var i = 0; i < value.length; i++) {
      final entry = value[i];
      if (entry is! int || entry < 0 || entry > 255) {
        return Uint8List(0);
      }
      bytes[i] = entry;
    }
    return bytes;
  }
  return Uint8List(0);
}
