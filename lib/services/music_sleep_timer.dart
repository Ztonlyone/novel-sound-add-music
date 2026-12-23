import 'package:flutter/foundation.dart';

/// 定时关闭模式：关闭、播完当前曲目后停止、自定义时长后停止。
enum MusicSleepTimerMode { off, endOfTrack, duration }

/// 定时关闭最小/最大自定义时长（分钟）。
const int kMusicSleepTimerMinMinutes = 1;
const int kMusicSleepTimerMaxMinutes = 600;

/// 定时关闭状态（会话级，不持久化跨进程）。
@immutable
class MusicSleepTimerState {
  const MusicSleepTimerState.off()
    : mode = MusicSleepTimerMode.off,
      remaining = Duration.zero;

  const MusicSleepTimerState.endOfTrack()
    : mode = MusicSleepTimerMode.endOfTrack,
      remaining = Duration.zero;

  const MusicSleepTimerState.duration({required this.remaining})
    : mode = MusicSleepTimerMode.duration;

  final MusicSleepTimerMode mode;

  /// 自定义时长模式剩余时间（由单调 Stopwatch 校准）；其他模式为 0。
  final Duration remaining;

  bool get isActive => mode != MusicSleepTimerMode.off;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MusicSleepTimerState &&
          other.mode == mode &&
          other.remaining == remaining;

  @override
  int get hashCode => Object.hash(mode, remaining);

  @override
  String toString() =>
      'MusicSleepTimerState(mode: ${mode.name}, remaining: $remaining)';
}

/// 剩余时长显示格式：不足 1 小时为 `mm:ss`，否则 `hh:mm:ss`（向上取整到秒）。
String formatMusicSleepTimerRemaining(Duration remaining) {
  final totalSeconds = remaining <= Duration.zero
      ? 0
      : (remaining.inMilliseconds / 1000).ceil();
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    return '${hours.toString().padLeft(2, '0')}:$mm:$ss';
  }
  return '$mm:$ss';
}
