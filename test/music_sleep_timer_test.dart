import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/music_sleep_timer.dart';

void main() {
  group('MusicSleepTimerState', () {
    test('off and end-of-track states have zero remaining and no deadline', () {
      const off = MusicSleepTimerState.off();
      expect(off.mode, MusicSleepTimerMode.off);
      expect(off.remaining, Duration.zero);
      expect(off.isActive, isFalse);

      const end = MusicSleepTimerState.endOfTrack();
      expect(end.mode, MusicSleepTimerMode.endOfTrack);
      expect(end.remaining, Duration.zero);
      expect(end.isActive, isTrue);
    });

    test('duration state carries remaining', () {
      const state = MusicSleepTimerState.duration(
        remaining: Duration(minutes: 15),
      );
      expect(state.mode, MusicSleepTimerMode.duration);
      expect(state.remaining, const Duration(minutes: 15));
      expect(state.isActive, isTrue);
    });

    test('equality, hashCode and toString cover all fields', () {
      const a = MusicSleepTimerState.duration(remaining: Duration(seconds: 30));
      const b = MusicSleepTimerState.duration(remaining: Duration(seconds: 30));
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
        a ==
            const MusicSleepTimerState.duration(
              remaining: Duration(seconds: 31),
            ),
        isFalse,
      );
      expect(a, isNot(const MusicSleepTimerState.endOfTrack()));
      expect(a.toString(), contains('duration'));
      expect(a.toString(), contains('remaining: 0:00:30'));
    });

    test('formats remaining duration as mm:ss or hh:mm:ss rounded up', () {
      expect(formatMusicSleepTimerRemaining(Duration.zero), '00:00');
      expect(
        formatMusicSleepTimerRemaining(const Duration(seconds: -5)),
        '00:00',
      );
      expect(
        formatMusicSleepTimerRemaining(const Duration(seconds: 1)),
        '00:01',
      );
      expect(
        formatMusicSleepTimerRemaining(const Duration(milliseconds: 1)),
        '00:01',
      );
      expect(
        formatMusicSleepTimerRemaining(const Duration(seconds: 65)),
        '01:05',
      );
      expect(
        formatMusicSleepTimerRemaining(const Duration(minutes: 15)),
        '15:00',
      );
      expect(
        formatMusicSleepTimerRemaining(const Duration(minutes: 600)),
        '10:00:00',
      );
      expect(
        formatMusicSleepTimerRemaining(
          const Duration(hours: 1, minutes: 2, seconds: 3),
        ),
        '01:02:03',
      );
    });
  });
}
