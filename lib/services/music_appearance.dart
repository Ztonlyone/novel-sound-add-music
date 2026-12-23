import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'music_library_store.dart';
import 'music_spectrum_style.dart';

/// 自定义播放背景图字节上限（8 MiB），与选图端/存储端保持一致。
const int kMaxMusicBackgroundBytes = 8 * 1024 * 1024;

/// 全屏播放页歌词字号档位。
enum MusicLyricFontSize { small, medium, large }

/// 歌词颜色选项；[auto] 表示沿用主题默认（基础色白 0.56 透明度、高亮白）。
enum MusicLyricColor {
  auto,
  white,
  pink,
  red,
  orange,
  yellow,
  green,
  cyan,
  blue,
  purple,
}

/// 持久化的歌词样式设置。
@immutable
class MusicLyricsStyle {
  const MusicLyricsStyle({
    this.fontSize = MusicLyricFontSize.medium,
    this.baseColor = MusicLyricColor.auto,
    this.highlightColor = MusicLyricColor.auto,
    this.karaokeGradient = true,
  });

  final MusicLyricFontSize fontSize;
  final MusicLyricColor baseColor;
  final MusicLyricColor highlightColor;
  final bool karaokeGradient;

  MusicLyricsStyle copyWith({
    MusicLyricFontSize? fontSize,
    MusicLyricColor? baseColor,
    MusicLyricColor? highlightColor,
    bool? karaokeGradient,
  }) => MusicLyricsStyle(
    fontSize: fontSize ?? this.fontSize,
    baseColor: baseColor ?? this.baseColor,
    highlightColor: highlightColor ?? this.highlightColor,
    karaokeGradient: karaokeGradient ?? this.karaokeGradient,
  );

  Map<String, dynamic> toMap() => <String, dynamic>{
    'fontSize': fontSize.name,
    'baseColor': baseColor.name,
    'highlightColor': highlightColor.name,
    'karaokeGradient': karaokeGradient,
  };

  /// 容错解析：非 Map、缺失或非法字段一律回退默认值。
  factory MusicLyricsStyle.fromMap(Object? raw) {
    if (raw is! Map) return const MusicLyricsStyle();
    try {
      final rawGradient = raw['karaokeGradient'];
      return MusicLyricsStyle(
        fontSize: _enumByName(
          MusicLyricFontSize.values,
          raw['fontSize'],
          MusicLyricFontSize.medium,
        ),
        baseColor: _enumByName(
          MusicLyricColor.values,
          raw['baseColor'],
          MusicLyricColor.auto,
        ),
        highlightColor: _enumByName(
          MusicLyricColor.values,
          raw['highlightColor'],
          MusicLyricColor.auto,
        ),
        karaokeGradient: rawGradient is bool ? rawGradient : true,
      );
    } catch (_) {
      return const MusicLyricsStyle();
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MusicLyricsStyle &&
          other.fontSize == fontSize &&
          other.baseColor == baseColor &&
          other.highlightColor == highlightColor &&
          other.karaokeGradient == karaokeGradient;

  @override
  int get hashCode =>
      Object.hash(fontSize, baseColor, highlightColor, karaokeGradient);

  @override
  String toString() =>
      'MusicLyricsStyle(fontSize: ${fontSize.name}, '
      'baseColor: ${baseColor.name}, highlightColor: ${highlightColor.name}, '
      'karaokeGradient: $karaokeGradient)';
}

/// 播放页背景类型：内置预设 / 当前曲目封面 / 用户导入的自定义图片。
enum MusicBackgroundKind { preset, cover, custom }

/// 持久化的播放页背景选择。
@immutable
class MusicBackground {
  const MusicBackground({
    this.kind = MusicBackgroundKind.preset,
    this.presetId = defaultPresetId,
    this.customPath = '',
  });

  static const String defaultPresetId = 'aurora';
  static const List<String> presetIds = <String>['aurora', 'dusk', 'ocean'];

  final MusicBackgroundKind kind;
  final String presetId;
  final String customPath;

  MusicBackground copyWith({
    MusicBackgroundKind? kind,
    String? presetId,
    String? customPath,
  }) => MusicBackground(
    kind: kind ?? this.kind,
    presetId: presetId ?? this.presetId,
    customPath: customPath ?? this.customPath,
  );

  Map<String, dynamic> toMap() => <String, dynamic>{
    'kind': kind.name,
    'presetId': presetId,
    'customPath': customPath,
  };

  /// 容错解析：
  /// - 非 Map / 非法 kind → 默认 preset `aurora`；
  /// - preset 的非法 id → `aurora`；
  /// - custom 的空路径 → preset `aurora`；
  /// - cover 始终保持 cover（忽略存储的 customPath）。
  factory MusicBackground.fromMap(Object? raw) {
    if (raw is! Map) return const MusicBackground();
    try {
      final kind = _enumByNameOrNull(MusicBackgroundKind.values, raw['kind']);
      if (kind == null) return const MusicBackground();
      final rawPreset = raw['presetId'];
      final presetId = rawPreset is String && presetIds.contains(rawPreset)
          ? rawPreset
          : defaultPresetId;
      if (kind == MusicBackgroundKind.preset) {
        return MusicBackground(
          kind: MusicBackgroundKind.preset,
          presetId: presetId,
        );
      }
      if (kind == MusicBackgroundKind.cover) {
        return MusicBackground(
          kind: MusicBackgroundKind.cover,
          presetId: presetId,
        );
      }
      final rawCustom = raw['customPath'];
      final customPath = rawCustom is String ? rawCustom : '';
      if (customPath.trim().isEmpty) return const MusicBackground();
      return MusicBackground(
        kind: MusicBackgroundKind.custom,
        presetId: presetId,
        customPath: customPath,
      );
    } catch (_) {
      return const MusicBackground();
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MusicBackground &&
          other.kind == kind &&
          other.presetId == presetId &&
          other.customPath == customPath;

  @override
  int get hashCode => Object.hash(kind, presetId, customPath);

  @override
  String toString() =>
      'MusicBackground(kind: ${kind.name}, presetId: $presetId, '
      'customPath: $customPath)';
}

T _enumByName<T extends Enum>(List<T> values, Object? raw, T fallback) =>
    _enumByNameOrNull(values, raw) ?? fallback;

T? _enumByNameOrNull<T extends Enum>(List<T> values, Object? raw) {
  if (raw is String) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
  }
  return null;
}

/// 当前行卡拉 OK 进度 0..1。
///
/// 规则（全部按毫秒整数运算）：
/// 1. `lineStart < 0` → 0；`position <= lineStart` → 0；
/// 2. 终点优先 `lineEnd`；否则 `trackDuration`（仅当大于 `lineStart`）；
///    否则 `lineStart + max(1200ms, (charCount ?? 8) * 220ms)`；
/// 3. `position >= end` → 1；否则 `(position - lineStart) / (end - lineStart)`。
double karaokeLineProgress({
  required Duration position,
  required Duration lineStart,
  Duration? lineEnd,
  Duration? trackDuration,
  int? charCount,
}) {
  if (lineStart.isNegative) return 0;
  final startMs = lineStart.inMilliseconds;
  final positionMs = position.inMilliseconds;
  if (positionMs <= startMs) return 0;

  final int endMs;
  if (lineEnd != null) {
    endMs = lineEnd.inMilliseconds;
  } else if (trackDuration != null && trackDuration.inMilliseconds > startMs) {
    endMs = trackDuration.inMilliseconds;
  } else {
    final chars = charCount ?? 8;
    endMs = startMs + math.max(1200, chars * 220);
  }
  if (positionMs >= endMs) return 1;
  final span = endMs - startMs;
  if (span <= 0) return 1;
  return ((positionMs - startMs) / span).clamp(0.0, 1.0).toDouble();
}

/// 当前行的结束时间（逐词/整行进度终点）。
///
/// 规则：`lineEnd` 非空且晚于 `lineStart` 时取 `lineEnd`；否则
/// `trackDuration` 非空且晚于 `lineStart` 时取 `trackDuration`；否则
/// `lineStart + max(1200ms, charCount * 220ms)`（`charCount` 默认 8）。
Duration karaokeLineEnd({
  required Duration lineStart,
  Duration? lineEnd,
  Duration? trackDuration,
  int charCount = 8,
}) {
  if (lineEnd != null && lineEnd > lineStart) return lineEnd;
  if (trackDuration != null && trackDuration > lineStart) {
    return trackDuration;
  }
  return lineStart + Duration(milliseconds: math.max(1200, charCount * 220));
}

/// 任意时间区间 `[start, end]` 内的线性进度 0..1（按微秒计算）。
///
/// `end <= start` 时：`position >= start` 返回 1，否则 0；
/// `position <= start` 返回 0；`position >= end` 返回 1；其余按比例并
/// clamp 到 0..1。
double karaokeRangeProgress(Duration position, Duration start, Duration end) {
  if (end <= start) return position >= start ? 1.0 : 0.0;
  if (position <= start) return 0.0;
  if (position >= end) return 1.0;
  final span = end.inMicroseconds - start.inMicroseconds;
  final elapsed = position.inMicroseconds - start.inMicroseconds;
  return (elapsed / span).clamp(0.0, 1.0).toDouble();
}

/// 歌词样式与播放背景的持久化门面。
///
/// 通知先于持久化：任何存储失败只会被吞掉，不影响当前会话的视觉状态。
class MusicAppearanceStore {
  /// 应用级共享实例（供桌面歌词等后台模块与页面共用同一状态）。
  static final MusicAppearanceStore instance = MusicAppearanceStore(
    library: MusicLibraryStore.instance,
  );

  MusicAppearanceStore({
    required this.library,
    MusicLyricsStyle? initialStyle,
    MusicBackground? initialBackground,
    MusicSpectrumStyle? initialSpectrumStyle,
  }) : lyricsStyle = ValueNotifier<MusicLyricsStyle>(
         initialStyle ?? const MusicLyricsStyle(),
       ),
       background = ValueNotifier<MusicBackground>(
         initialBackground ?? const MusicBackground(),
       ),
       spectrumStyle = ValueNotifier<MusicSpectrumStyle>(
         initialSpectrumStyle ?? const MusicSpectrumStyle(),
       );

  final MusicLibraryStore library;

  final ValueNotifier<MusicLyricsStyle> lyricsStyle;
  final ValueNotifier<MusicBackground> background;
  final ValueNotifier<MusicSpectrumStyle> spectrumStyle;

  bool _loaded = false;
  bool _disposed = false;

  bool get loaded => _loaded;

  /// 从库中加载已保存的样式、背景与频谱样式；幂等，读取/解析异常全部吞掉。
  ///
  /// 三条记录都缺失且库尚未就绪（`isReady == false` 或读取该属性抛错）时
  /// 不置 [loaded]，允许调用方在库就绪后重试；库就绪且确实无配置时才锁定；
  /// 任一记录非 null 时正常加载并锁定。
  Future<void> load() async {
    if (_loaded || _disposed) return;
    Map<String, dynamic>? rawStyle;
    try {
      rawStyle = library.lyricsStyleConfig();
    } catch (_) {
      // 读取失败保持当前值。
    }
    Map<String, dynamic>? rawBackground;
    try {
      rawBackground = library.playerBackgroundConfig();
    } catch (_) {
      // 读取失败保持当前值。
    }
    Map<String, dynamic>? rawSpectrum;
    try {
      rawSpectrum = library.spectrumStyleConfig();
    } catch (_) {
      // 读取失败保持当前值。
    }
    if (rawStyle != null && !_disposed) {
      try {
        lyricsStyle.value = MusicLyricsStyle.fromMap(rawStyle);
      } catch (_) {
        // 解析/通知失败保持当前值。
      }
    }
    if (rawBackground != null && !_disposed) {
      try {
        background.value = MusicBackground.fromMap(rawBackground);
      } catch (_) {
        // 解析/通知失败保持当前值。
      }
    }
    if (rawSpectrum != null && !_disposed) {
      try {
        spectrumStyle.value = MusicSpectrumStyle.fromMap(rawSpectrum);
      } catch (_) {
        // 解析/通知失败保持当前值。
      }
    }
    if (rawStyle == null && rawBackground == null && rawSpectrum == null) {
      var ready = false;
      try {
        ready = library.isReady;
      } catch (_) {
        ready = false;
      }
      if (!ready) return;
    }
    _loaded = true;
  }

  /// 先更新 [lyricsStyle]，再尽力持久化；持久化失败被吞掉。
  /// dispose 后为 no-op。
  Future<void> setLyricsStyle(MusicLyricsStyle style) async {
    if (_disposed) return;
    try {
      lyricsStyle.value = style;
    } catch (_) {
      // 通知失败不阻断持久化。
    }
    try {
      await library.saveLyricsStyleConfig(style.toMap());
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  /// 先更新 [background]，再尽力持久化；持久化失败被吞掉。
  ///
  /// 旧背景为 custom 且路径变化时，fire-and-forget 清理旧文件。
  /// dispose 后为 no-op。
  Future<void> setBackground(MusicBackground background) async {
    if (_disposed) return;
    final previous = this.background.value;
    try {
      this.background.value = background;
    } catch (_) {
      // 通知失败不阻断持久化。
    }
    if (previous.kind == MusicBackgroundKind.custom &&
        previous.customPath.isNotEmpty &&
        previous.customPath != background.customPath) {
      final stalePath = previous.customPath;
      try {
        unawaited(
          library
              .deleteBackgroundImage(stalePath)
              .catchError((Object _) => false),
        );
      } catch (_) {
        // 清理旧背景失败不影响背景切换。
      }
    }
    try {
      await library.savePlayerBackgroundConfig(background.toMap());
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  static const Set<String> _allowedExtensions = <String>{
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
  };

  static String? _backgroundExtensionFromName(String fileName) {
    var base = fileName;
    final slash = base.lastIndexOf(RegExp(r'[/\\]'));
    if (slash >= 0) base = base.substring(slash + 1);
    final dot = base.lastIndexOf('.');
    if (dot <= 0 || dot == base.length - 1) return null;
    final extension = base.substring(dot + 1).toLowerCase();
    return _allowedExtensions.contains(extension) ? extension : null;
  }

  static bool _matchesMagic(List<int> bytes, int offset, List<int> magic) {
    if (bytes.length < offset + magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[offset + i] != magic[i]) return false;
    }
    return true;
  }

  /// 按魔数识别背景图格式（仅用于文件名扩展名缺失或不在白名单时）。
  static String? _sniffBackgroundExtension(List<int> bytes) {
    if (_matchesMagic(bytes, 0, const [0xFF, 0xD8, 0xFF])) return 'jpg';
    if (_matchesMagic(bytes, 0, const [0x89, 0x50, 0x4E, 0x47])) return 'png';
    if (_matchesMagic(bytes, 0, const [0x47, 0x49, 0x46, 0x38])) return 'gif';
    if (_matchesMagic(bytes, 0, const [0x42, 0x4D])) return 'bmp';
    if (bytes.length >= 12 &&
        _matchesMagic(bytes, 0, const [0x52, 0x49, 0x46, 0x46]) &&
        _matchesMagic(bytes, 8, const [0x57, 0x45, 0x42, 0x50])) {
      return 'webp';
    }
    return null;
  }

  /// 校验字节数并解析格式后导入自定义背景图。
  ///
  /// 扩展名取 [fileName]，缺失或不在白名单时按字节魔数嗅探；识别不了返回
  /// null。成功：保存文件、切换为 custom 背景并返回文件路径；任何失败返回
  /// null。dispose 后为 no-op。
  Future<String?> importCustomBackground(
    List<int> bytes,
    String fileName,
  ) async {
    if (_disposed) return null;
    try {
      if (bytes.isEmpty || bytes.length > kMaxMusicBackgroundBytes) return null;
      final extension =
          _backgroundExtensionFromName(fileName) ??
          _sniffBackgroundExtension(bytes);
      if (extension == null) return null;
      final path = await library.saveBackgroundImage(bytes, extension);
      if (path == null || path.isEmpty) return null;
      await setBackground(
        MusicBackground(kind: MusicBackgroundKind.custom, customPath: path),
      );
      return path;
    } catch (_) {
      return null;
    }
  }

  /// 先更新 [spectrumStyle]，再尽力持久化；持久化失败被吞掉。
  /// dispose 后为 no-op。
  Future<void> setSpectrumStyle(MusicSpectrumStyle style) async {
    if (_disposed) return;
    try {
      spectrumStyle.value = style;
    } catch (_) {
      // 通知失败不阻断持久化。
    }
    try {
      await library.saveSpectrumStyleConfig(style.toMap());
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  /// 释放三个 notifier；重复调用安全。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    lyricsStyle.dispose();
    background.dispose();
    spectrumStyle.dispose();
  }
}
