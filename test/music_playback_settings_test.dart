import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/music_playback_settings.dart';

void main() {
  group('MusicPlaybackSettings', () {
    test('defaults enable fades, full volume and list mode', () {
      const settings = MusicPlaybackSettings();
      expect(settings.mode, MusicPlaybackMode.list);
      expect(settings.songFadeEnabled, isTrue);
      expect(settings.volumeFadeEnabled, isTrue);
      expect(settings.volume, 1.0);
      expect(settings.toMap(), {
        'mode': 'list',
        'songFadeEnabled': true,
        'volumeFadeEnabled': true,
        'volume': 1.0,
      });
    });

    test('mode cycle order is list → repeatOne → shuffle → list', () {
      expect(MusicPlaybackMode.list.next, MusicPlaybackMode.repeatOne);
      expect(MusicPlaybackMode.repeatOne.next, MusicPlaybackMode.shuffle);
      expect(MusicPlaybackMode.shuffle.next, MusicPlaybackMode.list);
    });

    test('round-trips every mode, flag and volume', () {
      for (final mode in MusicPlaybackMode.values) {
        for (final songFade in [true, false]) {
          for (final volumeFade in [true, false]) {
            for (final volume in [0.0, 0.25, 0.5, 1.0]) {
              final settings = MusicPlaybackSettings(
                mode: mode,
                songFadeEnabled: songFade,
                volumeFadeEnabled: volumeFade,
                volume: volume,
              );
              expect(MusicPlaybackSettings.fromMap(settings.toMap()), settings);
            }
          }
        }
      }
    });

    test('fromMap tolerates invalid fields and clamps volume', () {
      for (final raw in <Object?>[null, 'x', 42, <Object?>[], true]) {
        expect(
          MusicPlaybackSettings.fromMap(raw),
          const MusicPlaybackSettings(),
        );
      }
      expect(
        MusicPlaybackSettings.fromMap({
          'mode': 'bogus',
          'songFadeEnabled': 'yes',
          'volumeFadeEnabled': 1,
          'volume': 'loud',
        }),
        const MusicPlaybackSettings(),
      );
      expect(
        MusicPlaybackSettings.fromMap({
          'mode': 'shuffle',
          'songFadeEnabled': false,
          'volumeFadeEnabled': false,
          'volume': -2,
        }),
        const MusicPlaybackSettings(
          mode: MusicPlaybackMode.shuffle,
          songFadeEnabled: false,
          volumeFadeEnabled: false,
          volume: 0.0,
        ),
      );
      expect(MusicPlaybackSettings.fromMap({'volume': 3}).volume, 1.0);
      expect(MusicPlaybackSettings.fromMap({'volume': double.nan}).volume, 1.0);
      expect(
        MusicPlaybackSettings.fromMap({'volume': double.infinity}).volume,
        1.0,
      );
    });

    test('copyWith normalizes volume and preserves other fields', () {
      const base = MusicPlaybackSettings(
        mode: MusicPlaybackMode.repeatOne,
        songFadeEnabled: false,
        volumeFadeEnabled: false,
        volume: 0.5,
      );
      expect(base.copyWith(), base);
      expect(
        base.copyWith(mode: MusicPlaybackMode.shuffle).mode,
        MusicPlaybackMode.shuffle,
      );
      expect(base.copyWith(songFadeEnabled: true).songFadeEnabled, isTrue);
      expect(base.copyWith(volumeFadeEnabled: true).volumeFadeEnabled, isTrue);
      final clamped = base.copyWith(volume: 2.0);
      expect(clamped.volume, 1.0);
      expect(clamped.mode, base.mode);
      expect(clamped.songFadeEnabled, base.songFadeEnabled);
      expect(clamped.volumeFadeEnabled, base.volumeFadeEnabled);
      expect(base.copyWith(volume: -1).volume, 0.0);
      expect(base.copyWith(volume: double.nan).volume, 1.0);
    });

    test('equality, hashCode and toString cover all fields', () {
      const a = MusicPlaybackSettings(
        mode: MusicPlaybackMode.shuffle,
        songFadeEnabled: false,
        volumeFadeEnabled: false,
        volume: 0.3,
      );
      const b = MusicPlaybackSettings(
        mode: MusicPlaybackMode.shuffle,
        songFadeEnabled: false,
        volumeFadeEnabled: false,
        volume: 0.3,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == a.copyWith(mode: MusicPlaybackMode.list), isFalse);
      expect(a == a.copyWith(songFadeEnabled: true), isFalse);
      expect(a == a.copyWith(volumeFadeEnabled: true), isFalse);
      expect(a == a.copyWith(volume: 0.4), isFalse);
      expect(a.toString(), contains('shuffle'));
      expect(a.toString(), contains('volume: 0.3'));
    });

    test('normalizeMusicVolume clamps and defaults non-finite values', () {
      expect(normalizeMusicVolume(-1), 0.0);
      expect(normalizeMusicVolume(0.4), 0.4);
      expect(normalizeMusicVolume(2), 1.0);
      expect(normalizeMusicVolume(double.nan), 1.0);
      expect(normalizeMusicVolume(double.infinity), 1.0);
    });
  });
}
