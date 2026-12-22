import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_log.dart';
import 'music_library_store.dart';
import 'music_lyrics.dart';

final RegExp _lyricsPathSeparator = RegExp(r'[/\\]');
final RegExp _lyricsLeadingNumberPattern = RegExp(r'^[\(\[]?\s*\d+\s*[\)\]]?');
final RegExp _lyricsLeadingSeparators = RegExp(r'^[\s._\-、·]+');
final RegExp _lyricsDroppedCharacters = RegExp(r'[^\p{L}\p{N}]', unicode: true);

/// 归一化歌词匹配键。
///
/// 规则：
/// 1. 取 basename（同时接受 `/` 与 `\` 分隔，去掉目录）、去扩展名（最后一个
///    `.` 之后）；
/// 2. 去掉首尾空白后转小写；
/// 3. 去掉前导曲目编号：可选的 `(`/`[` + 数字 + `)`/`]`，或数字 + 可选分隔符
///    （空白、`.`、`-`、`_`、`、`、`·`），仅当数字后还有剩余文本时去掉
///    （纯数字名保留）；
/// 4. 只保留 Unicode 字母与数字（`RegExp(r'[\p{L}\p{N}]', unicode: true)`，
///    其他空白/标点移除）；
/// 5. 返回结果（可能为 `''`）。
String normalizeLyricsMatchKey(String name) =>
    _normalizeLyricsKey(name, stripExtension: true, stripDirectory: true);

String _normalizeLyricsKey(
  String name, {
  required bool stripExtension,
  required bool stripDirectory,
}) {
  var base = name;
  if (stripDirectory) {
    final separator = base.lastIndexOf(_lyricsPathSeparator);
    if (separator >= 0) {
      base = base.substring(separator + 1);
    }
  }
  if (stripExtension) {
    final dot = base.lastIndexOf('.');
    if (dot >= 0) {
      base = base.substring(0, dot);
    }
  }
  base = base.trim().toLowerCase();
  if (base.isEmpty) return '';

  final leadingNumber = _lyricsLeadingNumberPattern.firstMatch(base);
  if (leadingNumber != null) {
    var rest = base.substring(leadingNumber.end);
    rest = rest.replaceFirst(_lyricsLeadingSeparators, '').trim();
    if (rest.isNotEmpty) {
      base = rest;
    }
  }
  return base.replaceAll(_lyricsDroppedCharacters, '');
}

/// 把选中的歌词文件名匹配到曲库曲目：
/// 1. 歌词键 = [normalizeLyricsMatchKey]`(lyricsFileName)`；与每条曲目的
///    `sourceName` 键（只去扩展名一次，不切目录、不再二次去扩展名）比较，
///    收集所有相等的曲目；非空则返回这些（保持输入顺序）；
/// 2. 否则与 `track.title` 的键（不去扩展名、不切目录，避免把 `Dr. Dre`
///    截成 `Dr` 之类的假阳性）比较，返回相等的曲目；
/// 3. 都不中返回 `const <MusicTrack>[]`。
List<MusicTrack> matchLyricsTracks(
  String lyricsFileName,
  List<MusicTrack> tracks,
) {
  final key = normalizeLyricsMatchKey(lyricsFileName);
  if (key.isEmpty) return const <MusicTrack>[];
  final byFileName = <MusicTrack>[
    for (final track in tracks)
      if (_normalizeLyricsKey(
            track.sourceName,
            stripExtension: true,
            stripDirectory: false,
          ) ==
          key)
        track,
  ];
  if (byFileName.isNotEmpty) return byFileName;
  return <MusicTrack>[
    for (final track in tracks)
      if (_normalizeLyricsKey(
            track.title,
            stripExtension: false,
            stripDirectory: false,
          ) ==
          key)
        track,
  ];
}

/// 歌词加载/写入门面：读经 LRC 解析器，写委托 [MusicLibraryStore]。
class MusicLyricsStore {
  MusicLyricsStore({MusicLibraryStore? library})
    : _library = library ?? MusicLibraryStore.instance;

  static final MusicLyricsStore instance = MusicLyricsStore();

  /// 最近使用缓存上限 8 条（LRU：命中移到最新，超限淘汰最旧）。
  static const int maxCacheEntries = 8;

  static const int _maxLyricsBytes = LrcParser.maxFileBytes;

  final MusicLibraryStore _library;

  /// 歌词/挂载变更通知（[invalidate] / 成功 attach 后 +1）。
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  final Map<String, _LyricsCacheEntry> _cache = <String, _LyricsCacheEntry>{};
  int _cacheEpoch = 0;
  bool _disposed = false;

  /// 加载 [track] 的歌词。优先用库中最新记录（`_library.trackById(track.id)`；
  /// 找不到则用传入的 [track]）的 lyricsPath；为空/文件不存在/解析为空 → null。
  /// 永不抛异常；按 track.id 缓存（记录路径或记录对象变化时失效/重载）。
  Future<LrcDocument?> load(MusicTrack track) async {
    try {
      final record = _library.trackById(track.id) ?? track;
      final recordMap = record.toMap();
      final lyricsPath = record.lyricsPath;
      final cached = _cache[track.id];
      if (cached != null &&
          cached.lyricsPath == lyricsPath &&
          mapEquals(cached.recordMap, recordMap)) {
        // 命中：移到 LRU 最新位置。
        _cache
          ..remove(track.id)
          ..[track.id] = cached;
        return cached.document;
      }
      if (lyricsPath.trim().isEmpty) {
        _putCache(
          track.id,
          _LyricsCacheEntry(
            lyricsPath: lyricsPath,
            recordMap: recordMap,
            document: null,
          ),
        );
        return null;
      }
      final epoch = _cacheEpoch;
      final parsed = await LrcParser.parseFile(lyricsPath);
      final document = parsed == null || parsed.isEmpty ? null : parsed;
      if (epoch == _cacheEpoch) {
        _putCache(
          track.id,
          _LyricsCacheEntry(
            lyricsPath: lyricsPath,
            recordMap: recordMap,
            document: document,
          ),
        );
      }
      return document;
    } catch (error) {
      AppLog.w('music', '加载歌词失败 ${track.id}: $error');
      return null;
    }
  }

  /// `LrcParser.decodeBytes(bytes)` 解码为文本并解析；文档为空 → 返回 null
  /// 且不写文件；否则等价于 [attachText]。
  Future<MusicTrack?> attachBytes(MusicTrack track, List<int> bytes) async {
    final text = LrcParser.decodeBytes(bytes);
    final document = LrcParser.parse(text);
    if (document.isEmpty) return null;
    return attachText(track, text);
  }

  /// 空白文本或 UTF-8 > 512 KiB → 返回 null（不写文件、不抛）；
  /// 否则调用 `_library.attachLyricsText(track.id, text)`，成功后使该曲目缓存
  /// 失效、`changes.value++`，返回更新后的曲目。
  Future<MusicTrack?> attachText(MusicTrack track, String text) async {
    if (text.trim().isEmpty) return null;
    if (utf8.encode(text).length > _maxLyricsBytes) return null;
    final updated = await _library.attachLyricsText(track.id, text);
    if (updated == null) return null;
    _dropCache(track.id);
    _bumpChanges();
    return updated;
  }

  /// 读外挂 `.lrc` 文件（不存在/读取失败/超过 512 KiB → null），再走
  /// [attachBytes]。
  Future<MusicTrack?> importSidecar(MusicTrack track, String lrcPath) async {
    List<int> bytes;
    try {
      if (lrcPath.trim().isEmpty) return null;
      final file = File(lrcPath);
      if (!await file.exists()) return null;
      if (await file.length() > _maxLyricsBytes) return null;
      bytes = await file.readAsBytes();
    } catch (error) {
      AppLog.w('music', '读取外挂歌词失败 $lrcPath: $error');
      return null;
    }
    if (bytes.length > _maxLyricsBytes) return null;
    return attachBytes(track, bytes);
  }

  /// 丢弃指定曲目缓存并 `changes.value++`。
  void invalidate(String trackId) {
    _dropCache(trackId);
    _bumpChanges();
  }

  /// 释放 [changes]。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cache.clear();
    changes.dispose();
  }

  void _dropCache(String trackId) {
    _cache.remove(trackId);
    _cacheEpoch++;
  }

  void _bumpChanges() {
    if (_disposed) return;
    changes.value++;
  }

  void _putCache(String trackId, _LyricsCacheEntry entry) {
    _cache.remove(trackId);
    _cache[trackId] = entry;
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }
}

class _LyricsCacheEntry {
  const _LyricsCacheEntry({
    required this.lyricsPath,
    required this.recordMap,
    required this.document,
  });

  final String lyricsPath;
  final Map<String, dynamic> recordMap;
  final LrcDocument? document;
}
