import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/music_playback_settings.dart';

void main() {
  group('MusicPlaybackSettings', () {
    test('defaults enable fades, full volume, 1x speed and list mode', () {
      const settings = MusicPlaybackSettings();
      expect(settings.mode, MusicPlaybackMode.list);
      expect(settings.playbackRate, 1.0);
      expect(settings.songFadeEnabled, isTrue);
      expect(settings.volumeFadeEnabled, isTrue);
      expect(settings.volume, 1.0);
      expect(settings.toMap(), {
        'mode': 'list',
        'playbackRate': 1.0,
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

    test('round-trips every mode, flag, volume and playback rate', () {
      for (final mode in MusicPlaybackMode.values) {
        for (final rate in [0.5, 1.0, 1.25, 2.35, 3.0]) {
          for (final songFade in [true, false]) {
            for (final volumeFade in [true, false]) {
              for (final volume in [0.0, 0.25, 0.5, 1.0]) {
                final settings = MusicPlaybackSettings(
                  mode: mode,
                  playbackRate: rate,
                  songFadeEnabled: songFade,
                  volumeFadeEnabled: volumeFade,
                  volume: volume,
                );
                expect(
                  MusicPlaybackSettings.fromMap(settings.toMap()),
                  settings,
                );
              }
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
      expect(
        MusicPlaybackSettings.fromMap({'playbackRate': 'fast'}).playbackRate,
        1.0,
      );
      expect(
        MusicPlaybackSettings.fromMap({'playbackRate': 0}).playbackRate,
        1.0,
      );
      expect(
        MusicPlaybackSettings.fromMap({'playbackRate': -2}).playbackRate,
        1.0,
      );
      expect(
        MusicPlaybackSettings.fromMap({
          'playbackRate': double.nan,
        }).playbackRate,
        1.0,
      );
      expect(
        MusicPlaybackSettings.fromMap({
          'playbackRate': double.infinity,
        }).playbackRate,
        1.0,
      );
      expect(
        MusicPlaybackSettings.fromMap({'playbackRate': 0.1}).playbackRate,
        0.5,
      );
      expect(
        MusicPlaybackSettings.fromMap({'playbackRate': 9}).playbackRate,
        3.0,
      );
      expect(
        MusicPlaybackSettings.fromMap({'playbackRate': 1.237}).playbackRate,
        1.24,
      );
      expect(
        MusicPlaybackSettings.fromMap({
          'mode': 'shuffle',
          'playbackRate': 1.75,
        }),
        const MusicPlaybackSettings(
          mode: MusicPlaybackMode.shuffle,
          playbackRate: 1.75,
        ),
      );
    });

    test('copyWith normalizes volume/rate and preserves other fields', () {
      const base = MusicPlaybackSettings(
        mode: MusicPlaybackMode.repeatOne,
        playbackRate: 1.5,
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
      expect(clamped.playbackRate, base.playbackRate);
      expect(clamped.songFadeEnabled, base.songFadeEnabled);
      expect(clamped.volumeFadeEnabled, base.volumeFadeEnabled);
      expect(base.copyWith(volume: -1).volume, 0.0);
      expect(base.copyWith(volume: double.nan).volume, 1.0);
      expect(base.copyWith(playbackRate: 1.77).playbackRate, 1.77);
      expect(base.copyWith(playbackRate: 10).playbackRate, 3.0);
      expect(base.copyWith(playbackRate: 0.1).playbackRate, 0.5);
      expect(base.copyWith(playbackRate: double.nan).playbackRate, 1.0);
      final changedRate = base.copyWith(playbackRate: 2.0);
      expect(changedRate.mode, base.mode);
      expect(changedRate.volume, base.volume);
      expect(changedRate.songFadeEnabled, base.songFadeEnabled);
      expect(changedRate.volumeFadeEnabled, base.volumeFadeEnabled);
    });

    test('equality, hashCode and toString cover all fields', () {
      const a = MusicPlaybackSettings(
        mode: MusicPlaybackMode.shuffle,
        playbackRate: 1.25,
        songFadeEnabled: false,
        volumeFadeEnabled: false,
        volume: 0.3,
      );
      const b = MusicPlaybackSettings(
        mode: MusicPlaybackMode.shuffle,
        playbackRate: 1.25,
        songFadeEnabled: false,
        volumeFadeEnabled: false,
        volume: 0.3,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == a.copyWith(mode: MusicPlaybackMode.list), isFalse);
      expect(a == a.copyWith(playbackRate: 1.5), isFalse);
      expect(a == a.copyWith(songFadeEnabled: true), isFalse);
      expect(a == a.copyWith(volumeFadeEnabled: true), isFalse);
      expect(a == a.copyWith(volume: 0.4), isFalse);
      expect(a.toString(), contains('shuffle'));
      expect(a.toString(), contains('playbackRate: 1.25'));
      expect(a.toString(), contains('volume: 0.3'));
    });

    test('copyWith normalizes a directly constructed rate on later edits', () {
      const raw = MusicPlaybackSettings(playbackRate: 9);
      expect(raw.copyWith().playbackRate, 3.0);
      expect(raw.copyWith(mode: MusicPlaybackMode.shuffle).playbackRate, 3.0);
      expect(raw.toMap()['playbackRate'], 3.0);
      expect(
        const MusicPlaybackSettings(
          playbackRate: 0.1,
        ).copyWith(songFadeEnabled: false).playbackRate,
        0.5,
      );
    });

    test('normalizeMusicVolume clamps and defaults non-finite values', () {
      expect(normalizeMusicVolume(-1), 0.0);
      expect(normalizeMusicVolume(0.4), 0.4);
      expect(normalizeMusicVolume(2), 1.0);
      expect(normalizeMusicVolume(double.nan), 1.0);
      expect(normalizeMusicVolume(double.infinity), 1.0);
    });

    test(
      'normalizeMusicPlaybackRate clamps, rounds and defaults invalid values',
      () {
        expect(kMusicPlaybackRatePresets, containsAll([1.0, 1.5, 2.0]));
        expect(normalizeMusicPlaybackRate(0.5), 0.5);
        expect(normalizeMusicPlaybackRate(1.25), 1.25);
        expect(normalizeMusicPlaybackRate(3.0), 3.0);
        expect(normalizeMusicPlaybackRate(0.2), 0.5);
        expect(normalizeMusicPlaybackRate(8), 3.0);
        expect(normalizeMusicPlaybackRate(1.237), 1.24);
        expect(normalizeMusicPlaybackRate(0), 1.0);
        expect(normalizeMusicPlaybackRate(-1), 1.0);
        expect(normalizeMusicPlaybackRate(double.nan), 1.0);
        expect(normalizeMusicPlaybackRate(double.infinity), 1.0);
      },
    );
  });
}
