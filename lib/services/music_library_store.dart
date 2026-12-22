import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';
import 'music_formats.dart';
import 'music_metadata.dart';

/// One imported local audio file.
@immutable
class MusicTrack {
  const MusicTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.filePath,
    required this.sourceName,
    required this.sizeBytes,
    required this.addedAt,
    this.durationMs = 0,
    this.coverPath = '',
    this.lyricsPath = '',
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final String filePath;
  final String sourceName;
  final int sizeBytes;
  final int addedAt;
  final int durationMs;

  /// 封面图片在应用音乐目录 `covers/` 下的绝对路径；无封面时为 `''`。
  final String coverPath;

  /// 歌词文件在应用音乐目录 `lyrics/<id>.lrc` 的绝对路径；无歌词时为 `''`。
  final String lyricsPath;

  String get subtitle =>
      [artist, album].where((v) => v.trim().isNotEmpty).join(' · ');

  MusicTrack copyWith({
    int? durationMs,
    String? coverPath,
    String? lyricsPath,
  }) => MusicTrack(
    id: id,
    title: title,
    artist: artist,
    album: album,
    filePath: filePath,
    sourceName: sourceName,
    sizeBytes: sizeBytes,
    addedAt: addedAt,
    durationMs: durationMs ?? this.durationMs,
    coverPath: coverPath ?? this.coverPath,
    lyricsPath: lyricsPath ?? this.lyricsPath,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'filePath': filePath,
    'sourceName': sourceName,
    'sizeBytes': sizeBytes,
    'addedAt': addedAt,
    'durationMs': durationMs,
    'coverPath': coverPath,
    'lyricsPath': lyricsPath,
  };

  static MusicTrack? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString() ?? '';
    final filePath = raw['filePath']?.toString() ?? '';
    if (id.isEmpty || filePath.isEmpty) return null;
    final rawLyricsPath = raw['lyricsPath'];
    return MusicTrack(
      id: id,
      title: raw['title']?.toString() ?? p.basenameWithoutExtension(filePath),
      artist: raw['artist']?.toString() ?? '',
      album: raw['album']?.toString() ?? '',
      filePath: filePath,
      sourceName: raw['sourceName']?.toString() ?? p.basename(filePath),
      sizeBytes: _asInt(raw['sizeBytes']),
      addedAt: _asInt(raw['addedAt']),
      durationMs: _asInt(raw['durationMs']),
      coverPath: raw['coverPath']?.toString() ?? '',
      lyricsPath: rawLyricsPath is String ? rawLyricsPath : '',
    );
  }
}

/// 容错整数解析：损坏字段（字符串数字、bool、NaN/Infinity 等）回退到 0，
/// 不让 TypeError/UnsupportedError 拖垮整条记录或播放状态。
int _asInt(Object? value) {
  if (value is num && value.isFinite) return value.toInt();
  return 0;
}

/// A picked file waiting to be copied into the private music directory.
/// Why one source could not be imported by [MusicLibraryStore.importSources].
///
/// [reason] is one of `unsupported`, `too_large`, `storage` or `read_failed`.
@immutable
class MusicImportFailure {
  const MusicImportFailure({required this.name, required this.reason});

  final String name;
  final String reason;
}

/// Outcome of one [MusicLibraryStore.importSources] batch.
///
/// [imported] and [skipped] keep the historical counters; [failures] breaks
/// down the skipped sources that failed for a concrete reason (duplicates and
/// missing files are still counted in [skipped] without a failure entry).
@immutable
class MusicImportResult {
  const MusicImportResult({
    required this.imported,
    required this.skipped,
    this.failures = const <MusicImportFailure>[],
  });

  final int imported;
  final int skipped;
  final List<MusicImportFailure> failures;
}

@immutable
class MusicImportSource {
  const MusicImportSource({required this.path, required this.name});

  final String path;
  final String name;
}

/// Last playback session, restored after a cold start.
@immutable
class MusicPlaybackState {
  const MusicPlaybackState({
    required this.queueIds,
    required this.index,
    required this.positionMs,
  });

  final List<String> queueIds;
  final int index;
  final int positionMs;
}

/// Local music library. Audio files are copied into the app support directory;
/// the box only holds plain maps, matching the other stores in this repo.
class MusicLibraryStore {
  MusicLibraryStore({
    HiveInterface? hive,
    Future<Directory> Function()? directoryResolver,
  }) : _hive = hive ?? Hive,
       _dirResolver = directoryResolver;

  static final MusicLibraryStore instance = MusicLibraryStore();

  static const boxName = 'music_library_v1';
  static const _keyPrefix = 'track:';
  static const _stateKey = 'state:playback';
  static const _directoryName = 'music';
  static const _coversDirectoryName = 'covers';
  static const _lyricsDirectoryName = 'lyrics';

  /// 内嵌封面超过 5 MB 通常说明把整张扫描图或其他大图塞进了标签；
  /// 跳过保存以免应用私有目录被少量曲目迅速撑爆（正常专辑封面远小于此）。
  static const _maxCoverBytes = 5 * 1024 * 1024;

  /// 歌词文本 UTF-8 字节上限，与 `LrcParser.maxFileBytes` 一致。
  static const _maxLyricsBytes = 512 * 1024;

  final HiveInterface _hive;
  final Future<Directory> Function()? _dirResolver;
  Box<dynamic>? _box;
  Future<Directory>? _directoryFuture;
  Future<void> _operationTail = Future<void>.value();
  final Random _random = Random();

  /// Bumped after every mutation so pages can rebuild without polling.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  bool get isReady => _box?.isOpen ?? false;

  /// Optional data: a failed open only degrades the music page.
  Future<void> warmUp() async {
    if (isReady) return;
    try {
      _box = await _hive.openBox<dynamic>(boxName);
    } catch (error) {
      AppLog.w('music', '音乐库不可用: $error');
    }
  }

  Future<Box<dynamic>?> _ready() async {
    if (!isReady) await warmUp();
    final box = _box;
    return box != null && box.isOpen ? box : null;
  }

  List<MusicTrack> tracks() {
    final box = _box;
    if (box == null || !box.isOpen) return const <MusicTrack>[];
    final rows = <MusicTrack>[
      for (final key in box.keys)
        if (key is String && key.startsWith(_keyPrefix))
          ?MusicTrack.fromMap(box.get(key)),
    ];
    rows.sort((a, b) {
      final byAdded = a.addedAt.compareTo(b.addedAt);
      return byAdded != 0 ? byAdded : a.title.compareTo(b.title);
    });
    return rows;
  }

  MusicTrack? trackById(String id) {
    final box = _box;
    if (box == null || !box.isOpen) return null;
    return MusicTrack.fromMap(box.get('$_keyPrefix$id'));
  }

  Future<Directory> _musicDirectory() async {
    final cached = _directoryFuture;
    if (cached != null) return cached;
    final future = _resolveMusicDirectory();
    _directoryFuture = future;
    try {
      return await future;
    } catch (_) {
      // 不缓存失败的 Future：下次调用可重新解析/创建目录。
      if (identical(_directoryFuture, future)) _directoryFuture = null;
      rethrow;
    }
  }

  Future<Directory> _resolveMusicDirectory() async {
    final root =
        await (_dirResolver?.call() ?? getApplicationSupportDirectory());
    final dir = Directory(p.join(root.path, _directoryName));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Files larger than this use a chunked stream copy when [onFileProgress]
  /// is provided so byte-level progress can be reported.
  static const _chunkedCopyThresholdBytes = 1024 * 1024;
  static const _progressReportBytes = 256 * 1024;
  static const _progressReportIntervalMs = 100;

  /// Copies picked files into the private music directory. Files already
  /// imported (same name and size) are skipped. Concurrent calls are
  /// serialized so the same file cannot be imported twice in parallel.
  ///
  /// Sources whose extension is not in [kSupportedAudioExtensions] are
  /// rejected before any I/O and reported through [MusicImportResult.failures]
  /// with reason `unsupported`. [onFileProgress] receives byte progress
  /// `(name, copiedBytes, totalBytes)` while copying files larger than 1 MiB
  /// and a final callback with `copiedBytes == totalBytes` per copied file.
  Future<MusicImportResult> importSources(
    List<MusicImportSource> sources, {
    void Function(int done, int total)? onProgress,
    void Function(String name, int copiedBytes, int totalBytes)? onFileProgress,
  }) {
    return _serialize(
      () => _importSourcesSerial(
        sources,
        onProgress: onProgress,
        onFileProgress: onFileProgress,
      ),
    );
  }

  /// 串行执行会改动库/文件的异步操作，避免 import / attach / remove /
  /// updateDuration 交错导致幽灵记录、丢字段或孤儿歌词。异常只传给本次
  /// 调用方，不影响队列后续操作（`finally` 总会推进）。
  Future<T> _serialize<T>(Future<T> Function() action) {
    final previous = _operationTail;
    final release = Completer<void>();
    _operationTail = release.future;
    return () async {
      await previous;
      try {
        return await action();
      } finally {
        release.complete();
      }
    }();
  }

  Future<MusicImportResult> _importSourcesSerial(
    List<MusicImportSource> sources, {
    void Function(int done, int total)? onProgress,
    void Function(String name, int copiedBytes, int totalBytes)? onFileProgress,
  }) async {
    final box = await _ready();
    if (box == null) throw StateError('音乐库存储不可用');
    final known = <String>{
      for (final track in tracks()) '${track.sourceName}|${track.sizeBytes}',
    };
    var directory = await _musicDirectory();
    var imported = 0;
    var skipped = 0;
    final failures = <MusicImportFailure>[];
    for (var i = 0; i < sources.length; i++) {
      final source = sources[i];
      File? target;
      var coverPath = '';
      var lyricsPath = '';
      try {
        if (!isSupportedAudioName(source.name)) {
          failures.add(
            MusicImportFailure(name: source.name, reason: 'unsupported'),
          );
          skipped++;
        } else {
          final file = File(source.path);
          if (!await file.exists()) {
            skipped++;
          } else {
            final sizeBytes = await file.length();
            if (!known.add('${source.name}|$sizeBytes')) {
              skipped++;
            } else {
              final id = _newId();
              final extension = canonicalAudioExtension(source.name);
              target = File(p.join(directory.path, '$id.$extension'));
              if (onFileProgress != null &&
                  sizeBytes > _chunkedCopyThresholdBytes) {
                await _copyWithProgress(
                  file,
                  target,
                  sizeBytes,
                  source.name,
                  onFileProgress,
                );
              } else {
                await file.copy(target.path);
                onFileProgress?.call(source.name, sizeBytes, sizeBytes);
              }
              // 从已落盘的副本解析标签：元数据与库里实际保留的字节一致；
              // 解析永不抛出（readMusicTags 契约），仍兜底避免拖垮导入。
              MusicTags? tags;
              try {
                tags = await readMusicTags(target.path);
              } catch (error) {
                AppLog.w('music', '读取标签失败 ${source.name}: $error');
              }
              final tagTitle = tags?.title?.trim();
              final title = tagTitle != null && tagTitle.isNotEmpty
                  ? tagTitle
                  : _titleFromName(source.name);
              final artist = tags?.artist?.trim() ?? '';
              final album = tags?.album?.trim() ?? '';
              coverPath = tags != null && tags.hasPicture
                  ? await _writeCover(id, tags, directory)
                  : '';
              final embeddedLyrics = tags?.lyrics;
              lyricsPath =
                  embeddedLyrics != null && embeddedLyrics.trim().isNotEmpty
                  ? await _writeLyrics(id, embeddedLyrics, directory)
                  : '';
              final track = MusicTrack(
                id: id,
                title: title,
                artist: artist,
                album: album,
                filePath: target.path,
                sourceName: source.name,
                sizeBytes: sizeBytes,
                addedAt: DateTime.now().millisecondsSinceEpoch,
                coverPath: coverPath,
                lyricsPath: lyricsPath,
              );
              await box.put('$_keyPrefix$id', track.toMap());
              imported++;
            }
          }
        }
      } catch (error) {
        AppLog.w('music', '导入失败 ${source.name}: $error');
        // 任一步失败都清理本次已落盘的音频与封面，不留半截/孤儿文件；
        // 只删本次新建的 target，不碰旧记录的文件。
        await _cleanupImportArtifacts(target, coverPath, lyricsPath);
        failures.add(
          MusicImportFailure(
            name: source.name,
            reason: _failureReasonFor(error),
          ),
        );
        if (error is FileSystemException) {
          // 目录可能被外部删除：重置缓存，后续来源可重建目录。
          _directoryFuture = null;
          try {
            directory = await _musicDirectory();
          } catch (rebuildError) {
            AppLog.w('music', '重建音乐目录失败: $rebuildError');
          }
        }
        skipped++;
      }
      onProgress?.call(i + 1, sources.length);
    }
    if (imported > 0) changes.value++;
    return MusicImportResult(
      imported: imported,
      skipped: skipped,
      failures: List<MusicImportFailure>.unmodifiable(failures),
    );
  }

  /// Maps an import exception to a [MusicImportFailure.reason]. Out-of-space
  /// errors (POSIX ENOSPC 28, Windows ERROR_DISK_FULL 112 /
  /// ERROR_HANDLE_DISK_FULL 39, or known English message fragments) are
  /// attributed to `storage`; everything else is `read_failed`.
  static String _failureReasonFor(Object error) {
    if (error is FileSystemException) {
      final code = error.osError?.errorCode;
      final message = '${error.message} ${error.osError?.message ?? ''}'
          .toLowerCase();
      if (code == 28 ||
          code == 39 ||
          code == 112 ||
          message.contains('no space') ||
          message.contains('not enough space') ||
          message.contains('disk full')) {
        return 'storage';
      }
    }
    return 'read_failed';
  }

  /// Streams [source] into [target] in bounded chunks and reports byte
  /// progress at most every 100 ms or 256 KiB. The final callback always
  /// arrives with `copiedBytes == totalBytes`.
  Future<void> _copyWithProgress(
    File source,
    File target,
    int totalBytes,
    String name,
    void Function(String name, int copiedBytes, int totalBytes) onFileProgress,
  ) async {
    final sink = target.openWrite();
    var copied = 0;
    var reported = 0;
    final stopwatch = Stopwatch()..start();
    var lastReportMs = 0;
    try {
      await for (final chunk in source.openRead()) {
        sink.add(chunk);
        copied += chunk.length;
        final nowMs = stopwatch.elapsedMilliseconds;
        if (copied - reported >= _progressReportBytes ||
            nowMs - lastReportMs >= _progressReportIntervalMs) {
          reported = copied;
          lastReportMs = nowMs;
          onFileProgress(name, copied, totalBytes);
        }
      }
      // 不要先 flush：IOSink 在写入异步失败后 flush() 可能永不完成，
      // close() 会正常暴露错误，让 importSources 能清理半成品并继续。
      await sink.close();
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {
        // 关闭半成品流失败不影响错误归因；target 交由外层统一清理。
      }
      rethrow;
    }
    if (reported < totalBytes) {
      onFileProgress(name, totalBytes, totalBytes);
    }
  }

  Future<void> _cleanupImportArtifacts(
    File? target,
    String coverPath,
    String lyricsPath,
  ) async {
    if (target != null) {
      try {
        if (await target.exists()) await target.delete();
      } catch (error) {
        AppLog.w('music', '清理导入音频失败 ${target.path}: $error');
      }
    }
    if (coverPath.isNotEmpty) {
      try {
        final cover = File(coverPath);
        if (await cover.exists()) await cover.delete();
      } catch (error) {
        AppLog.w('music', '清理导入封面失败 $coverPath: $error');
      }
    }
    if (lyricsPath.isNotEmpty) {
      try {
        final lyrics = File(lyricsPath);
        if (await lyrics.exists()) await lyrics.delete();
      } catch (error) {
        AppLog.w('music', '清理导入歌词失败 $lyricsPath: $error');
      }
    }
  }

  /// 把封面字节写到 `<music>/covers/<id>.<ext>`；任何失败只记日志并返回 `''`。
  Future<String> _writeCover(
    String id,
    MusicTags tags,
    Directory musicDirectory,
  ) async {
    final data = tags.pictureData;
    if (data == null || data.isEmpty) return '';
    if (data.length > _maxCoverBytes) {
      AppLog.w('music', '封面过大（${data.length} 字节），跳过: $id');
      return '';
    }
    File? cover;
    try {
      final covers = Directory(
        p.join(musicDirectory.path, _coversDirectoryName),
      );
      if (!await covers.exists()) await covers.create(recursive: true);
      cover = File(p.join(covers.path, '$id.${_coverExtension(tags)}'));
      await cover.writeAsBytes(data, flush: true);
      return cover.path;
    } catch (error) {
      AppLog.w('music', '写入封面失败 $id: $error');
      if (cover != null) {
        try {
          if (await cover.exists()) await cover.delete();
        } catch (_) {
          // 清理半成品失败不影响导入结果。
        }
      }
      return '';
    }
  }

  /// 把内嵌歌词以 UTF-8 写到 `<music>/lyrics/<id>.lrc`；超过上限或任何失败
  /// 只记日志并清理半成品，返回 `''`，绝不阻断导入。
  Future<String> _writeLyrics(
    String id,
    String lyrics,
    Directory musicDirectory,
  ) async {
    File? file;
    try {
      final bytes = utf8.encode(lyrics);
      if (bytes.length > _maxLyricsBytes) {
        AppLog.w('music', '歌词过大（${bytes.length} 字节），跳过: $id');
        return '';
      }
      final lyricsDir = Directory(
        p.join(musicDirectory.path, _lyricsDirectoryName),
      );
      if (!await lyricsDir.exists()) await lyricsDir.create(recursive: true);
      file = File(p.join(lyricsDir.path, '$id.lrc'));
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (error) {
      AppLog.w('music', '写入歌词失败 $id: $error');
      if (file != null) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {
          // 清理半成品失败不影响导入结果。
        }
      }
      return '';
    }
  }

  static String _coverExtension(MusicTags tags) {
    final mime = tags.pictureMime?.trim().toLowerCase() ?? '';
    switch (mime) {
      case 'image/jpeg':
      case 'image/jpg':
        return 'jpg';
      case 'image/png':
        return 'png';
      case 'image/gif':
        return 'gif';
      case 'image/bmp':
        return 'bmp';
      default:
        break;
    }
    final data = tags.pictureData;
    if (data != null) {
      final sniffed = _sniffImageExtension(data);
      if (sniffed != null) return sniffed;
    }
    return 'bin';
  }

  static String? _sniffImageExtension(Uint8List data) {
    if (data.length >= 3 &&
        data[0] == 0xFF &&
        data[1] == 0xD8 &&
        data[2] == 0xFF) {
      return 'jpg';
    }
    if (data.length >= 8 &&
        data[0] == 0x89 &&
        data[1] == 0x50 &&
        data[2] == 0x4E &&
        data[3] == 0x47) {
      return 'png';
    }
    if (data.length >= 6 &&
        data[0] == 0x47 &&
        data[1] == 0x49 &&
        data[2] == 0x46) {
      return 'gif';
    }
    if (data.length >= 2 && data[0] == 0x42 && data[1] == 0x4D) {
      return 'bmp';
    }
    return null;
  }

  Future<void> remove(MusicTrack track) {
    return _serialize(() => _removeSerial(track));
  }

  Future<void> _removeSerial(MusicTrack track) async {
    final box = await _ready();
    if (box == null) throw StateError('音乐库存储不可用');
    // 队列内重新读取最新记录：若此前排队的 attach 已更新 lyricsPath，
    // 或 updateDuration 改过字段，都以最新文件路径为准清理，避免孤儿歌词。
    final latest = trackById(track.id) ?? track;
    final directory = await _musicDirectory();
    final filePath = latest.filePath;
    if (!p.isAbsolute(filePath) ||
        !_isWithinDirectory(directory.path, filePath)) {
      // 与封面一样防越界：只记录与跳过，不删音乐目录之外的文件。
      AppLog.w('music', '忽略越界的音频路径 $filePath');
    } else {
      final file = File(filePath);
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException catch (error) {
        _directoryFuture = null;
        bool stillExists;
        try {
          stillExists = await file.exists();
        } catch (_) {
          stillExists = true;
        }
        if (stillExists) {
          // 文件仍在但删除失败：保留记录并向上抛，避免静默丢记录。
          AppLog.w('music', '删除文件失败 $filePath: $error');
          rethrow;
        }
        // 与 exists 之间的竞争：文件已被挪走，视为原本不存在，继续删记录。
        AppLog.w('music', '删除文件时文件已不存在 $filePath: $error');
      }
    }
    // 先删文件再删记录：文件删除失败时记录仍保留。
    await box.delete('$_keyPrefix${latest.id}');
    if (latest.coverPath.isNotEmpty) await _deleteCover(latest.coverPath);
    if (latest.lyricsPath.isNotEmpty) await _deleteLyrics(latest.lyricsPath);
    changes.value++;
  }

  /// 只删除 `_musicDirectory()/covers` 之下的封面文件，防止被篡改的
  /// `coverPath` 借删除操作删掉应用外部的任意文件。
  Future<void> _deleteCover(String coverPath) async {
    try {
      if (!p.isAbsolute(coverPath)) {
        AppLog.w('music', '忽略非绝对路径的封面 $coverPath');
        return;
      }
      final directory = await _musicDirectory();
      final coversRoot = p.join(directory.path, _coversDirectoryName);
      if (!_isWithinDirectory(coversRoot, coverPath)) {
        AppLog.w('music', '忽略越界的封面路径 $coverPath');
        return;
      }
      final cover = File(coverPath);
      if (await cover.exists()) await cover.delete();
    } catch (error) {
      AppLog.w('music', '删除封面失败 $coverPath: $error');
    }
  }

  /// 只删除 `_musicDirectory()/lyrics` 之下的歌词文件，防止被篡改的
  /// `lyricsPath` 借删除操作删掉应用外部的任意文件。
  Future<void> _deleteLyrics(String lyricsPath) async {
    try {
      if (!p.isAbsolute(lyricsPath)) {
        AppLog.w('music', '忽略非绝对路径的歌词 $lyricsPath');
        return;
      }
      final directory = await _musicDirectory();
      final lyricsRoot = p.join(directory.path, _lyricsDirectoryName);
      if (!_isWithinDirectory(lyricsRoot, lyricsPath)) {
        AppLog.w('music', '忽略越界的歌词路径 $lyricsPath');
        return;
      }
      final file = File(lyricsPath);
      if (await file.exists()) await file.delete();
    } catch (error) {
      AppLog.w('music', '删除歌词失败 $lyricsPath: $error');
    }
  }

  /// 把 UTF-8 [content] 写入 `music/lyrics/<trackId>.lrc` 并把记录里的
  /// `lyricsPath` 更新为该路径；返回更新后的曲目。曲目不存在返回 null。
  /// 库不可用抛 StateError；content 为空白或 UTF-8 字节 > 512 KiB 抛
  /// ArgumentError；写入失败重新抛出 FileSystemException（不留下半截文件）。
  ///
  /// 与其他写操作串行。覆盖已有歌词时先写同目录临时文件，再把旧目标改名为
  /// 备份、提交新文件；`box.put` 失败会恢复旧备份并清理新文件再 rethrow，
  /// 旧歌词不会因覆盖失败而丢失；成功后清理备份（失败仅记日志）。
  Future<MusicTrack?> attachLyricsText(String trackId, String content) {
    return _serialize(() async {
      final box = await _ready();
      if (box == null) throw StateError('音乐库存储不可用');
      _validateTrackId(trackId);
      if (content.trim().isEmpty) {
        throw ArgumentError.value(content, 'content', '歌词内容不能为空');
      }
      final bytes = utf8.encode(content);
      if (bytes.length > _maxLyricsBytes) {
        throw ArgumentError.value(
          bytes.length,
          'content',
          '歌词超过 $_maxLyricsBytes 字节上限',
        );
      }
      final track = trackById(trackId);
      if (track == null) return null;
      final directory = await _musicDirectory();
      final lyricsDir = Directory(p.join(directory.path, _lyricsDirectoryName));
      final target = File(p.join(lyricsDir.path, '$trackId.lrc'));
      final stamp =
          '${DateTime.now().microsecondsSinceEpoch}_'
          '${_random.nextInt(1 << 20).toRadixString(16)}';
      final temp = File('${target.path}.tmp-$stamp');
      final backup = File('${target.path}.bak-$stamp');
      var hasTemp = false;
      var hasBackup = false;
      var targetIsNew = false;
      try {
        if (!await lyricsDir.exists()) await lyricsDir.create(recursive: true);
        hasTemp = true;
        await temp.writeAsBytes(bytes, flush: true);
        if (await target.exists()) {
          await target.rename(backup.path);
          hasBackup = true;
        }
        await temp.rename(target.path);
        hasTemp = false;
        targetIsNew = true;
        final updated = track.copyWith(lyricsPath: target.path);
        await box.put('$_keyPrefix$trackId', updated.toMap());
        if (hasBackup) {
          hasBackup = false;
          try {
            if (await backup.exists()) await backup.delete();
          } catch (error) {
            AppLog.w('music', '删除歌词备份失败 ${backup.path}: $error');
          }
        }
        changes.value++;
        return updated;
      } catch (_) {
        if (targetIsNew) await _deletePartialLyricsFile(target);
        if (hasBackup) {
          try {
            if (await backup.exists()) {
              if (!await target.exists()) {
                await backup.rename(target.path);
              } else {
                await _deletePartialLyricsFile(backup);
              }
            }
            hasBackup = false;
          } catch (error) {
            AppLog.w('music', '恢复旧歌词失败 ${backup.path}: $error');
          }
        }
        if (hasTemp) await _deletePartialLyricsFile(temp);
        rethrow;
      }
    });
  }

  static void _validateTrackId(String trackId) {
    if (trackId.isEmpty ||
        trackId == '.' ||
        trackId == '..' ||
        trackId.contains('/') ||
        trackId.contains('\\')) {
      throw ArgumentError.value(trackId, 'trackId', '非法曲目 id');
    }
  }

  Future<void> _deletePartialLyricsFile(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 清理半成品失败不掩盖原始错误。
    }
  }

  /// `candidate` 是否位于 `root` 目录之内（相对路径不算）。
  /// Windows 下先统一小写，避免盘符/目录大小写差异导致误判。
  static bool _isWithinDirectory(String root, String candidate) {
    if (!p.isAbsolute(candidate)) return false;
    var rootPath = p.normalize(root);
    var candidatePath = p.normalize(candidate);
    if (Platform.isWindows) {
      rootPath = rootPath.toLowerCase();
      candidatePath = candidatePath.toLowerCase();
    }
    return p.isWithin(rootPath, candidatePath);
  }

  /// Playback reports the real duration once the decoder knows it.
  ///
  /// 在串行队列内重新读取最新记录再写回，避免与 attach/remove 交错时
  /// 用旧快照覆盖掉刚写入的 lyricsPath 等字段。
  Future<void> updateDuration(String id, int durationMs) {
    return _serialize(() => _updateDurationSerial(id, durationMs));
  }

  Future<void> _updateDurationSerial(String id, int durationMs) async {
    final box = await _ready();
    if (box == null || durationMs <= 0) return;
    final track = trackById(id);
    if (track == null || track.durationMs == durationMs) return;
    await box.put(
      '$_keyPrefix$id',
      track.copyWith(durationMs: durationMs).toMap(),
    );
    changes.value++;
  }

  Future<MusicPlaybackState?> playbackState() async {
    final box = await _ready();
    final raw = box?.get(_stateKey);
    if (raw is! Map) return null;
    final ids = raw['queueIds'];
    return MusicPlaybackState(
      queueIds: [
        if (ids is List)
          for (final id in ids) id.toString(),
      ],
      index: _asInt(raw['index']),
      positionMs: _asInt(raw['positionMs']),
    );
  }

  Future<void> savePlaybackState(MusicPlaybackState state) async {
    final box = await _ready();
    if (box == null) return;
    await box.put(_stateKey, {
      'queueIds': state.queueIds,
      'index': state.index,
      'positionMs': state.positionMs,
    });
  }

  String _newId() =>
      'music_${DateTime.now().microsecondsSinceEpoch}_'
      '${_random.nextInt(1 << 20).toRadixString(16)}';

  static String _titleFromName(String name) {
    final base = p.basenameWithoutExtension(name).trim();
    final stripped = base
        .replaceFirst(RegExp(r'^\s*\d{1,3}[\s._-]+'), '')
        .replaceAll('_', ' ')
        .trim();
    return stripped.isEmpty ? base : stripped;
  }
}
