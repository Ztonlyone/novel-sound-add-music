import 'package:flutter/foundation.dart';

/// 本地音乐播放模式：列表顺序、单曲循环、随机播放。
enum MusicPlaybackMode { list, repeatOne, shuffle }

/// 模式切换顺序：列表播放 → 单曲循环 → 随机播放 → 列表播放。
extension MusicPlaybackModeCycle on MusicPlaybackMode {
  MusicPlaybackMode get next {
    switch (this) {
      case MusicPlaybackMode.list:
        return MusicPlaybackMode.repeatOne;
      case MusicPlaybackMode.repeatOne:
        return MusicPlaybackMode.shuffle;
      case MusicPlaybackMode.shuffle:
        return MusicPlaybackMode.list;
    }
  }
}

/// 歌曲渐入/渐出与音量渐变时长（真实时间，毫秒级）。
const Duration kMusicSongFadeInDuration = Duration(milliseconds: 280);
const Duration kMusicSongFadeOutDuration = Duration(milliseconds: 220);
const Duration kMusicVolumeFadeDuration = Duration(milliseconds: 180);

/// 渐变音量更新的节拍（约 30ms 一次，足够平滑且不过度调用原生）。
const Duration kMusicVolumeFadeStep = Duration(milliseconds: 30);

/// 将播放器音量（用户目标/物理音量）规范到 0..1；NaN/Infinity 回退满音量。
double normalizeMusicVolume(double value) {
  if (!value.isFinite) return 1.0;
  return value.clamp(0.0, 1.0).toDouble();
}

/// 音乐倍速范围（与听书/媒体会话 0.5–3.0× 保持一致）。
const double kMusicPlaybackRateMin = 0.5;
const double kMusicPlaybackRateMax = 3.0;
const double kMusicPlaybackRateDefault = 1.0;

/// 播放设置面板的常用倍速档位；其它值通过「自定义…」输入。
const List<double> kMusicPlaybackRatePresets = <double>[
  0.5,
  0.75,
  1.0,
  1.25,
  1.5,
  2.0,
  3.0,
];

/// 将播放倍速规范到 0.5..3.0 并保留最多两位小数。
///
/// 非有限数或非正数（无效输入/损坏存档）回退默认 1.0；超出范围的正数夹紧。
double normalizeMusicPlaybackRate(double value) {
  if (!value.isFinite || value <= 0) return kMusicPlaybackRateDefault;
  final clamped = value
      .clamp(kMusicPlaybackRateMin, kMusicPlaybackRateMax)
      .toDouble();
  return (clamped * 100).roundToDouble() / 100;
}

/// 持久化的播放设置：播放模式、播放倍速、歌曲淡入淡出开关、音量渐变开关、应用内音量。
@immutable
class MusicPlaybackSettings {
  const MusicPlaybackSettings({
    this.mode = MusicPlaybackMode.list,
    this.playbackRate = kMusicPlaybackRateDefault,
    this.songFadeEnabled = true,
    this.volumeFadeEnabled = true,
    this.volume = 1.0,
  });

  final MusicPlaybackMode mode;
  final bool songFadeEnabled;
  final bool volumeFadeEnabled;

  /// 播放倍速（0.5..3.0×，最多两位小数，默认 1.0×）。
  final double playbackRate;

  /// 应用内播放音量目标（0..1），与系统媒体音量相乘。
  final double volume;

  MusicPlaybackSettings copyWith({
    MusicPlaybackMode? mode,
    double? playbackRate,
    bool? songFadeEnabled,
    bool? volumeFadeEnabled,
    double? volume,
  }) => MusicPlaybackSettings(
    mode: mode ?? this.mode,
    playbackRate: normalizeMusicPlaybackRate(playbackRate ?? this.playbackRate),
    songFadeEnabled: songFadeEnabled ?? this.songFadeEnabled,
    volumeFadeEnabled: volumeFadeEnabled ?? this.volumeFadeEnabled,
    volume: volume == null ? this.volume : normalizeMusicVolume(volume),
  );

  Map<String, dynamic> toMap() => <String, dynamic>{
    'mode': mode.name,
    'playbackRate': normalizeMusicPlaybackRate(playbackRate),
    'songFadeEnabled': songFadeEnabled,
    'volumeFadeEnabled': volumeFadeEnabled,
    'volume': normalizeMusicVolume(volume),
  };

  /// 容错解析：非法字段各自回退默认值；未知模式 → 列表播放。
  factory MusicPlaybackSettings.fromMap(Object? raw) {
    if (raw is! Map) return const MusicPlaybackSettings();
    try {
      MusicPlaybackMode mode = MusicPlaybackMode.list;
      final rawMode = raw['mode'];
      if (rawMode is String) {
        for (final value in MusicPlaybackMode.values) {
          if (value.name == rawMode) {
            mode = value;
            break;
          }
        }
      }
      final rawRate = raw['playbackRate'];
      final rawSongFade = raw['songFadeEnabled'];
      final rawVolumeFade = raw['volumeFadeEnabled'];
      final rawVolume = raw['volume'];
      return MusicPlaybackSettings(
        mode: mode,
        playbackRate: rawRate is num
            ? normalizeMusicPlaybackRate(rawRate.toDouble())
            : kMusicPlaybackRateDefault,
        songFadeEnabled: rawSongFade is bool ? rawSongFade : true,
        volumeFadeEnabled: rawVolumeFade is bool ? rawVolumeFade : true,
        volume: rawVolume is num
            ? normalizeMusicVolume(rawVolume.toDouble())
            : 1.0,
      );
    } catch (_) {
      return const MusicPlaybackSettings();
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MusicPlaybackSettings &&
          other.mode == mode &&
          other.playbackRate == playbackRate &&
          other.songFadeEnabled == songFadeEnabled &&
          other.volumeFadeEnabled == volumeFadeEnabled &&
          other.volume == volume;

  @override
  int get hashCode => Object.hash(
    mode,
    playbackRate,
    songFadeEnabled,
    volumeFadeEnabled,
    volume,
  );

  @override
  String toString() =>
      'MusicPlaybackSettings(mode: ${mode.name}, '
      'playbackRate: $playbackRate, '
      'songFadeEnabled: $songFadeEnabled, '
      'volumeFadeEnabled: $volumeFadeEnabled, volume: $volume)';
}
