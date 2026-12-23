import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/services/music_audio_fx.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_playback_settings.dart';
import 'package:fqapp/services/music_sleep_timer.dart';
import 'package:fqapp/services/music_player.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/platform_channel.dart';

const _nativeChannel = 'fqapp/native_player';
const _audioFxChannel = 'fqapp/music_audio_fx';
const _eventsChannel = 'fqapp/native_player/events';

/// Native player ids must be unique for the whole test file: `NativePlayer`
/// retires an id for 30 seconds after dispose and drops events for retired ids.
int _playerIdCounter = 1000;
int _textureIdCounter = 1;

/// One broadcast bus shared by every test: `NativePlayer` keeps a global
/// subscription across tests and never re-subscribes while it is alive.
final _eventBus = StreamController<dynamic>.broadcast(sync: true);

void main() {
  late Directory temp;
  late _NativeHost host;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fqapp-music-player-');
    Hive.init(temp.path);
    await MusicLibraryStore.instance.warmUp();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    host = _NativeHost(_eventBus);
    PlatformChannels.invoke = host.invoke;
    PlatformChannels.events = (name) =>
        name == _eventsChannel ? _eventBus.stream : const Stream.empty();
    PlatformChannels.callbacks.clear();
    NativePlayer.clearRemoteCommandHandler();
  });

  tearDown(() async {
    try {
      // A failed create releases the previous NativePlayer and cancels its
      // periodic state timer, leaving no pending timer behind.
      if (host.createAttempts > 0) {
        host.failCreate = true;
        await MusicPlayer.instance.playQueue([_track(temp, 'cleanup')], 0);
      }
    } finally {
      NativePlayer.clearRemoteCommandHandler();
      PlatformChannels.invoke = null;
      PlatformChannels.events = null;
      PlatformChannels.callbacks.clear();
      debugDefaultTargetPlatformOverride = null;
      await Hive.close();
      try {
        await Hive.deleteBoxFromDisk(MusicLibraryStore.boxName);
      } catch (_) {}
      try {
        await temp.delete(recursive: true);
      } catch (_) {}
    }
  });

  test(
    'an empty queue toggle does nothing and does not touch native channels',
    () async {
      final player = MusicPlayer.instance;
      final notifications = _recordNotifications();

      expect(player.queue, isEmpty);
      expect(player.current, isNull);
      await player.toggle();
      await player.stopIfTrack('missing');
      await _settle();

      expect(host.calls, isEmpty);
      expect(notifications, isEmpty);
      expect(player.queue, isEmpty);
      expect(player.current, isNull);
      expect(player.playing, isFalse);
    },
  );

  test(
    'restore rebuilds queue and pending position without playing, and toggle loads there',
    () async {
      final player = MusicPlayer.instance;
      final t1 = _track(
        temp,
        't1',
        artist: '歌手',
        durationMs: 180000,
        addedAt: 1,
      );
      final t2 = _track(temp, 't2', durationMs: 200000, addedAt: 2);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.putAll({
        'track:${t1.id}': t1.toMap(),
        'track:${t2.id}': t2.toMap(),
        'state:playback': {
          'queueIds': ['ghost', t1.id, t2.id, 'ghost-2'],
          'index': 99,
          'positionMs': 13000,
        },
      });
      final notifications = _recordNotifications();

      await player.restore();
      await _settle();

      expect(player.queue.map((track) => track.id), [t1.id, t2.id]);
      expect(player.current?.id, t2.id);
      expect(player.hasPrevious, isTrue);
      expect(player.hasNext, isFalse);
      expect(player.playing, isFalse);
      expect(player.position, const Duration(milliseconds: 13000));
      expect(player.duration, const Duration(milliseconds: 200000));
      expect(notifications, hasLength(1));
      expect(host.calls, isEmpty);

      // Changing the stored state and restoring again is idempotent.
      await box.put('state:playback', {
        'queueIds': [t1.id],
        'index': 0,
        'positionMs': 5000,
      });
      await player.restore();
      await _settle();
      expect(player.queue.map((track) => track.id), [t1.id, t2.id]);
      expect(player.current?.id, t2.id);
      expect(player.position, const Duration(milliseconds: 13000));
      expect(notifications, hasLength(1));
      expect(host.calls, isEmpty);

      await player.toggle();
      await _settle();

      final create = host.lastCall('create');
      final args = create.arguments as Map;
      expect(args['cdnUrl'], Uri.file(t2.filePath).toString());
      expect(args['keyHex'], '');
      expect(args['startPositionMs'], 13000);
      expect(args['audioOnly'], isTrue);
      expect(player.queue.map((track) => track.id), [t1.id, t2.id]);
      expect(player.current?.id, t2.id);
      expect(player.playing, isTrue);
      expect(player.position, const Duration(milliseconds: 13000));
      expect(notifications.length, greaterThan(1));
    },
  );

  test(
    'playQueue clamps the index and loads the file URI with an empty key',
    () async {
      final player = MusicPlayer.instance;
      final t0 = _track(temp, 't0', durationMs: 90000, addedAt: 1);
      final t1 = _track(temp, 't1', durationMs: 95000, addedAt: 2);
      final notifications = _recordNotifications();

      await player.playQueue([t0, t1], -7);
      await _settle();

      expect(player.queue.map((track) => track.id), [t0.id, t1.id]);
      expect(player.current?.id, t0.id);
      expect(player.hasPrevious, isFalse);
      expect(player.hasNext, isTrue);
      expect(notifications, isNotEmpty);
      expect(() => player.queue.add(t0), throwsUnsupportedError);
      var args = host.lastCall('create').arguments as Map;
      expect(args['cdnUrl'], Uri.file(t0.filePath).toString());
      expect(args['keyHex'], '');
      expect(args.containsKey('startPositionMs'), isFalse);
      expect(args['audioOnly'], isTrue);
      expect(player.playing, isTrue);

      host.calls.clear();
      notifications.clear();

      await player.playQueue([t0, t1], 99);
      await _settle();

      expect(player.current?.id, t1.id);
      expect(player.hasPrevious, isTrue);
      expect(player.hasNext, isFalse);
      expect(notifications, isNotEmpty);
      final disposeIndex = host.calls.indexWhere(
        (call) => call.method == 'dispose',
      );
      final createIndex = host.calls.indexWhere(
        (call) => call.method == 'create',
      );
      expect(disposeIndex, greaterThanOrEqualTo(0));
      expect(createIndex, greaterThan(disposeIndex));
      args = host.lastCall('create').arguments as Map;
      expect(args['cdnUrl'], Uri.file(t1.filePath).toString());
      expect(args['keyHex'], '');
      expect(args.containsKey('startPositionMs'), isFalse);
    },
  );

  test(
    'last track completion rewinds to zero, replays on toggle and handles a second end',
    () async {
      final player = MusicPlayer.forTesting();
      final track = _track(temp, 'only', durationMs: 60000);
      await player.playQueue([track], 0);
      await _settle();
      expect(player.playing, isTrue);
      expect(player.hasNext, isFalse);

      host.calls.clear();
      await host.emit('completed', true);
      await _wait();

      expect(player.playing, isFalse);
      expect(player.position, Duration.zero);
      expect(host.callsOf('pause'), isNotEmpty);
      expect(host.callsOf('seek'), isNotEmpty);
      final state = await MusicLibraryStore.instance.playbackState();
      expect(state?.queueIds, [track.id]);
      expect(state?.index, 0);
      expect(state?.positionMs, 0);

      host.calls.clear();
      await player.toggle();
      await _settle();
      expect(player.playing, isTrue);
      expect(player.position, Duration.zero);
      expect(host.callsOf('seek'), isNotEmpty);
      expect(host.callsOf('play'), isNotEmpty);

      // A second completion must be handled as well.
      host.calls.clear();
      await host.emit('completed', true);
      await _wait();
      expect(player.playing, isFalse);
      expect(player.position, Duration.zero);
      expect(host.callsOf('pause'), isNotEmpty);
      expect(host.callsOf('seek'), isNotEmpty);

      await player.stop();
      await _settle();
    },
  );

  test(
    'restore resets a saved position at or past the track end back to zero',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final nearEnd = _track(temp, 'near-end', durationMs: 10000, addedAt: 1);
      await box.putAll({
        'track:${nearEnd.id}': nearEnd.toMap(),
        'state:playback': {
          'queueIds': [nearEnd.id],
          'index': 0,
          'positionMs': 9500,
        },
      });
      final player = MusicPlayer.forTesting();
      await player.restore();
      expect(player.position, const Duration(milliseconds: 9500));

      await player.toggle();
      await _settle();

      var args = host.lastCall('create').arguments as Map;
      expect(args.containsKey('startPositionMs'), isFalse);
      expect(player.playing, isTrue);
      expect(player.position, Duration.zero);
      await player.stop();
      await _settle();

      // Exactly one second before the end is also treated as the tail.
      await box.put('state:playback', {
        'queueIds': [nearEnd.id],
        'index': 0,
        'positionMs': 9000,
      });
      final boundary = MusicPlayer.forTesting();
      await boundary.restore();
      await boundary.toggle();
      await _settle();
      args = host.lastCall('create').arguments as Map;
      expect(args.containsKey('startPositionMs'), isFalse);
      expect(boundary.position, Duration.zero);
      await boundary.stop();
      await _settle();
    },
  );

  test('create failure releases the player and toggle rebuilds it', () async {
    final player = MusicPlayer.forTesting();
    final track = _track(temp, 'retry', durationMs: 30000);
    host.failCreate = true;
    await player.playQueue([track], 0);
    await _settle();

    expect(player.error, isNotNull);
    expect(player.current?.id, track.id);
    expect(player.playing, isFalse);
    expect(host.createAttempts, 1);

    host.failCreate = false;
    await player.toggle();
    await _settle();

    expect(player.error, isNull);
    expect(player.playing, isTrue);
    expect(host.createAttempts, 2);
    expect(player.current?.id, track.id);
    await player.stop();
    await _settle();
  });

  test('player error events are surfaced and allow a reload', () async {
    final player = MusicPlayer.forTesting();
    final track = _track(temp, 'error', durationMs: 30000);
    await player.playQueue([track], 0);
    await _settle();

    await host.emit('error', 'decoder failed');
    await _settle();
    expect(player.error, isNotNull);
    expect(player.playing, isFalse);

    await player.toggle();
    await _settle();
    expect(player.error, isNull);
    expect(player.playing, isTrue);
    expect(host.createAttempts, 2);
    await player.stop();
    await _settle();
  });

  test(
    'remote actions dispatch play, pause and interruption commands',
    () async {
      final player = MusicPlayer.forTesting();
      final t0 = _track(temp, 'r0', durationMs: 60000, addedAt: 1);
      final t1 = _track(temp, 'r1', durationMs: 60000, addedAt: 2);
      await player.playQueue([t0, t1], 0);
      await _settle();
      expect(player.playing, isTrue);

      Future<void> send(String action) async {
        await PlatformChannels.notify(_nativeChannel, 'onNotificationAction', {
          'action': action,
        });
        await _settle();
      }

      host.calls.clear();
      await send('pause');
      expect(player.playing, isFalse);
      expect(host.callsOf('pause'), isNotEmpty);

      host.calls.clear();
      await send('play');
      expect(player.playing, isTrue);
      expect(host.callsOf('play'), isNotEmpty);

      host.calls.clear();
      await send('interruptionPause');
      expect(player.playing, isFalse);
      expect(host.callsOf('pause'), isNotEmpty);

      host.calls.clear();
      await send('interruptionResume');
      expect(player.playing, isTrue);
      expect(host.callsOf('play'), isNotEmpty);

      await player.stop();
      await _settle();
    },
  );

  test(
    'stop only tears down the foreground notification while owning the remote',
    () async {
      final owned = MusicPlayer.forTesting();
      await owned.playQueue([_track(temp, 'owned', durationMs: 60000)], 0);
      await _settle();
      await owned.seek(const Duration(seconds: 15));
      await _wait();
      host.calls.clear();
      await owned.stop();
      await _settle();
      expect(host.callsOf('stopListenForeground'), hasLength(1));
      expect(host.callsOf('dispose'), isNotEmpty);
      var state = await MusicLibraryStore.instance.playbackState();
      expect(state?.positionMs, 0);

      final stolen = MusicPlayer.forTesting();
      await stolen.playQueue([_track(temp, 'stolen', durationMs: 60000)], 0);
      await _settle();
      await stolen.seek(const Duration(seconds: 20));
      await _wait();
      NativePlayer.setRemoteCommandHandler(
        owner: 'other-owner',
        onAction: (_) {},
      );
      host.calls.clear();
      await stolen.stop();
      await _settle();
      expect(host.callsOf('stopListenForeground'), isEmpty);
      expect(host.callsOf('pause'), isNotEmpty);
      expect(host.callsOf('seek'), isNotEmpty);
      expect(host.callsOf('dispose'), isNotEmpty);
      expect(stolen.playing, isFalse);
      expect(stolen.position, Duration.zero);
      state = await MusicLibraryStore.instance.playbackState();
      expect(state?.positionMs, 0);
    },
  );

  test(
    'seek updates position, persists state and refreshes the foreground notification',
    () async {
      final player = MusicPlayer.forTesting();
      final track = _track(temp, 'seek', durationMs: 60000);
      await player.playQueue([track], 0);
      await _settle();
      host.calls.clear();

      await player.seek(const Duration(seconds: 12));
      expect(player.position, const Duration(seconds: 12));
      await _wait(250);

      final state = await MusicLibraryStore.instance.playbackState();
      expect(state?.queueIds, [track.id]);
      expect(state?.index, 0);
      expect(state?.positionMs, 12000);
      final foreground =
          host.lastCall('startListenForeground').arguments as Map;
      expect(foreground['positionMs'], 12000);
      expect(foreground['playing'], isTrue);
      expect(foreground['coverUrl'], '');
      expect(foreground['music'], isTrue);

      await player.stop();
      await _settle();
    },
  );

  test(
    'foreground notification sends local cover URI, music flag and clears cover when switching',
    () async {
      final player = MusicPlayer.forTesting();
      final cover = p.join(temp.path, 'music', 'covers', 'c0.jpg');
      final withCover = _track(
        temp,
        'c0',
        durationMs: 60000,
        addedAt: 1,
        coverPath: cover,
      );
      final withoutCover = _track(temp, 'c1', durationMs: 60000, addedAt: 2);
      await player.playQueue([withCover, withoutCover], 0);
      await _settle();

      var foreground = host.lastCall('startListenForeground').arguments as Map;
      expect(foreground['coverUrl'], Uri.file(cover).toString());
      expect(foreground['music'], isTrue);
      expect(foreground['title'], withCover.title);

      await player.next();
      await _settle();

      expect(player.current?.id, withoutCover.id);
      foreground = host.lastCall('startListenForeground').arguments as Map;
      expect(foreground['coverUrl'], '');
      expect(foreground['music'], isTrue);
      expect(foreground['title'], withoutCover.title);

      await player.stop();
      await _settle();
    },
  );

  test(
    'restore maps the saved track id into the filtered queue before clamping',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final t1 = _track(temp, 'm1', durationMs: 60000, addedAt: 1);
      final t2 = _track(temp, 'm2', durationMs: 60000, addedAt: 2);
      await box.putAll({
        'track:${t1.id}': t1.toMap(),
        'track:${t2.id}': t2.toMap(),
        'state:playback': {
          'queueIds': ['ghost', t1.id, t2.id],
          'index': 1,
          'positionMs': 4000,
        },
      });

      final mapped = MusicPlayer.forTesting();
      await mapped.restore();
      expect(mapped.queue.map((track) => track.id), [t1.id, t2.id]);
      expect(mapped.current?.id, t1.id);
      expect(mapped.hasPrevious, isFalse);
      expect(mapped.hasNext, isTrue);
      expect(mapped.position, const Duration(milliseconds: 4000));
      expect(host.calls, isEmpty);

      // When the stored id is gone, the index falls back to the clamped value.
      await box.put('state:playback', {
        'queueIds': ['ghost', t2.id],
        'index': 0,
        'positionMs': 1000,
      });
      final clamped = MusicPlayer.forTesting();
      await clamped.restore();
      expect(clamped.queue.map((track) => track.id), [t2.id]);
      expect(clamped.current?.id, t2.id);
      expect(clamped.position, const Duration(milliseconds: 1000));
    },
  );

  test(
    'stopIfTrack removes the track, adjusts the index and saves the remaining queue',
    () async {
      final player = MusicPlayer.forTesting();
      final t1 = _track(temp, 'q1', durationMs: 60000, addedAt: 1);
      final t2 = _track(temp, 'q2', durationMs: 60000, addedAt: 2);
      final t3 = _track(temp, 'q3', durationMs: 60000, addedAt: 3);
      final t4 = _track(temp, 'q4', durationMs: 60000, addedAt: 4);
      await player.playQueue([t1, t2, t3, t4], 1);
      await _settle();
      expect(player.current?.id, t2.id);

      await player.stopIfTrack(t1.id);
      await _settle();
      expect(player.queue.map((track) => track.id), [t2.id, t3.id, t4.id]);
      expect(player.current?.id, t2.id);
      expect(player.playing, isTrue);
      var state = await MusicLibraryStore.instance.playbackState();
      expect(state?.queueIds, [t2.id, t3.id, t4.id]);
      expect(state?.index, 0);

      await player.stopIfTrack(t4.id);
      await _settle();
      expect(player.queue.map((track) => track.id), [t2.id, t3.id]);
      expect(player.current?.id, t2.id);
      expect(player.playing, isTrue);
      state = await MusicLibraryStore.instance.playbackState();
      expect(state?.queueIds, [t2.id, t3.id]);
      expect(state?.index, 0);

      await player.stopIfTrack(t2.id);
      await _settle();
      expect(player.queue.map((track) => track.id), [t3.id]);
      expect(player.current, isNull);
      expect(player.playing, isFalse);
      expect(player.position, Duration.zero);
      expect(host.callsOf('dispose'), isNotEmpty);
      state = await MusicLibraryStore.instance.playbackState();
      expect(state?.queueIds, [t3.id]);
      expect(state?.positionMs, 0);

      // The remaining track can still be started from the cleared state.
      await player.toggle();
      await _settle();
      expect(player.current?.id, t3.id);
      expect(player.playing, isTrue);

      await player.stopIfTrack(t3.id);
      await _settle();
      expect(player.queue, isEmpty);
      expect(player.current, isNull);
      state = await MusicLibraryStore.instance.playbackState();
      expect(state?.queueIds, isEmpty);
    },
  );

  test(
    'disabled equalizer performs no audio fx channel calls during playback',
    () async {
      await MusicAudioFx.instance.detach();
      await MusicAudioFx.instance.reset();
      host.calls.clear();
      final player = MusicPlayer.forTesting();
      final track = _track(temp, 'eq-off', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();

      expect(player.playing, isTrue);
      expect(host.callsOf('probe'), isEmpty);
      expect(host.callsOf('apply'), isEmpty);
      expect(host.callsOf('release'), isEmpty);

      await player.stop();
      await _settle();
      expect(host.callsOf('apply'), isEmpty);
      expect(host.callsOf('release'), isEmpty);
    },
  );

  test(
    'enabled equalizer applies after create and releases on switch and stop',
    () async {
      await MusicAudioFx.instance.detach();
      await MusicAudioFx.instance.applyPreset('rock');
      host.calls.clear();
      final player = MusicPlayer.forTesting();
      final t0 = _track(temp, 'eq0', durationMs: 60000, addedAt: 1);
      final t1 = _track(temp, 'eq1', durationMs: 60000, addedAt: 2);

      await player.playQueue([t0, t1], 0);
      await _settle();

      final createIndex = host.calls.indexWhere(
        (call) => call.method == 'create',
      );
      final applyIndex = host.calls.indexWhere(
        (call) => call.method == 'apply',
      );
      expect(createIndex, greaterThanOrEqualTo(0));
      expect(applyIndex, greaterThan(createIndex));
      expect(host.callsOf('apply'), hasLength(1));
      expect(host.lastCall('apply').arguments, {
        'enabled': true,
        'levelsMb': [506, 48, 64, 460, 525],
      });

      host.calls.clear();
      await player.next();
      await _settle();
      final switchMethods = [for (final call in host.calls) call.method];
      final disposeIndex = switchMethods.indexOf('dispose');
      final releaseIndex = switchMethods.indexOf('release');
      final switchCreateIndex = switchMethods.indexOf('create');
      final switchApplyIndex = switchMethods.indexOf('apply');
      expect(disposeIndex, greaterThanOrEqualTo(0));
      expect(releaseIndex, greaterThan(disposeIndex));
      expect(switchCreateIndex, greaterThan(releaseIndex));
      expect(switchApplyIndex, greaterThan(switchCreateIndex));
      expect(host.callsOf('release'), hasLength(1));
      expect(host.callsOf('apply'), hasLength(1));

      host.calls.clear();
      await player.stop();
      await _settle();
      expect(host.callsOf('release'), hasLength(1));
      expect(host.callsOf('dispose'), isNotEmpty);
      final stopMethods = [for (final call in host.calls) call.method];
      expect(
        stopMethods.indexOf('release'),
        greaterThan(stopMethods.indexOf('dispose')),
      );
      await MusicAudioFx.instance.detach();
      expect(host.callsOf('release'), hasLength(1));
    },
  );

  test('equalizer failure paths do not leak apply or release calls', () async {
    await MusicAudioFx.instance.detach();
    await MusicAudioFx.instance.applyPreset('rock');
    host.calls.clear();
    final player = MusicPlayer.forTesting();
    final track = _track(temp, 'eq-fail', durationMs: 30000);

    host.failCreate = true;
    await player.playQueue([track], 0);
    await _settle();
    expect(player.error, isNotNull);
    expect(host.callsOf('probe'), isEmpty);
    expect(host.callsOf('apply'), isEmpty);
    expect(host.callsOf('release'), isEmpty);
    await MusicAudioFx.instance.detach();
    expect(host.callsOf('release'), isEmpty);

    host.failCreate = false;
    host.failPlay = true;
    host.calls.clear();
    await player.toggle();
    await _settle();
    expect(player.error, isNotNull);
    expect(player.playing, isFalse);
    expect(host.callsOf('apply').length, lessThanOrEqualTo(1));
    expect(host.callsOf('release').length, lessThanOrEqualTo(1));
    expect(
      host.callsOf('release').length,
      host.callsOf('apply').length,
      reason:
          'an applied EQ session must be released and stale attaches cancelled',
    );
    final releasesAfterFailure = host.callsOf('release').length;
    await MusicAudioFx.instance.detach();
    expect(host.callsOf('release').length, releasesAfterFailure);

    host.failPlay = false;
    host.calls.clear();
    await player.toggle();
    await _settle();
    expect(player.error, isNull);
    expect(player.playing, isTrue);
    expect(host.callsOf('apply'), hasLength(1));
    expect(host.lastCall('apply').arguments, {
      'enabled': true,
      'levelsMb': [506, 48, 64, 460, 525],
    });
    await player.stop();
    await _settle();
    expect(host.callsOf('release'), hasLength(1));
  });

  test(
    'positionTick follows every native position event while notifications stay per-second',
    () async {
      final player = MusicPlayer.forTesting();
      final track = _track(temp, 'tick', durationMs: 60000);
      await player.playQueue([track], 0);
      await _settle();

      final ticks = <Duration>[];
      void onTick() => ticks.add(player.positionTick.value);
      player.positionTick.addListener(onTick);
      addTearDown(() => player.positionTick.removeListener(onTick));
      final notifications = <int>[];
      void onNotify() => notifications.add(notifications.length + 1);
      player.addListener(onNotify);
      addTearDown(() => player.removeListener(onNotify));
      ticks.clear();
      notifications.clear();

      // 同一秒内的连续 position 事件：ticker 每次都立即更新，通知只发一次。
      await host.emit('position', 100);
      await host.emit('position', 300);
      expect(ticks, [
        const Duration(milliseconds: 100),
        const Duration(milliseconds: 300),
      ]);
      expect(player.positionTick.value, const Duration(milliseconds: 300));
      expect(player.position, const Duration(milliseconds: 300));
      expect(notifications, hasLength(1));

      await host.emit('position', 700);
      expect(ticks.last, const Duration(milliseconds: 700));
      expect(notifications, hasLength(1));

      // 进入下一秒后通知一次。
      await host.emit('position', 1100);
      expect(player.positionTick.value, const Duration(milliseconds: 1100));
      expect(ticks, hasLength(4));
      expect(notifications, hasLength(2));

      // 相同值不重复写入 ticker。
      await host.emit('position', 1100);
      expect(ticks, hasLength(4));
      expect(notifications, hasLength(2));

      await player.stop();
      await _settle();
    },
  );

  test(
    'positionTick stays in sync across restore, pending seek, load, native seek and stop',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final track = _track(temp, 'tick-sync', durationMs: 60000, addedAt: 1);
      await box.putAll({
        'track:${track.id}': track.toMap(),
        'state:playback': {
          'queueIds': [track.id],
          'index': 0,
          'positionMs': 5000,
        },
      });
      final player = MusicPlayer.forTesting();
      expect(player.positionTick.value, Duration.zero);

      await player.restore();
      expect(player.positionTick.value, const Duration(milliseconds: 5000));
      expect(player.positionTick.value, player.position);

      // 无 player 时 seek 直接同步 pending 位置与 ticker。
      await player.seek(const Duration(seconds: 9));
      expect(player.positionTick.value, const Duration(seconds: 9));

      await player.toggle();
      await _settle();
      expect(player.positionTick.value, const Duration(seconds: 9));
      final create = host.lastCall('create').arguments as Map;
      expect(create['startPositionMs'], 9000);

      await player.seek(const Duration(seconds: 14));
      expect(player.positionTick.value, const Duration(seconds: 14));
      expect(player.position, const Duration(seconds: 14));

      await host.emit('position', 15500);
      expect(player.positionTick.value, const Duration(milliseconds: 15500));

      await player.stop();
      await _settle();
      expect(player.positionTick.value, Duration.zero);
      expect(player.position, Duration.zero);

      await player.seek(const Duration(seconds: 3));
      expect(player.positionTick.value, const Duration(seconds: 3));
    },
  );

  test(
    'positionTick resets on failed load and stays aligned after player error release',
    () async {
      final player = MusicPlayer.forTesting();
      final t0 = _track(temp, 'tick-fail0', durationMs: 60000, addedAt: 1);
      final t1 = _track(temp, 'tick-fail1', durationMs: 60000, addedAt: 2);
      await player.playQueue([t0, t1], 0);
      await _settle();
      await host.emit('position', 4200);
      expect(player.positionTick.value, const Duration(milliseconds: 4200));

      host.failCreate = true;
      await player.playQueue([t0, t1], 1);
      await _settle();
      expect(player.error, isNotNull);
      expect(player.positionTick.value, Duration.zero);
      expect(player.positionTick.value, player.position);

      host.failCreate = false;
      await player.toggle();
      await _settle();
      expect(player.positionTick.value, Duration.zero);
      await host.emit('position', 2500);
      expect(player.positionTick.value, const Duration(milliseconds: 2500));

      await host.emit('error', 'boom');
      await _settle();
      expect(player.error, isNotNull);
      expect(player.position, const Duration(milliseconds: 2500));
      expect(player.positionTick.value, const Duration(milliseconds: 2500));

      await player.stop();
      await _settle();
      expect(player.positionTick.value, Duration.zero);
    },
  );
  test(
    'playback settings cycle, persist and restore from state:playback_settings',
    () async {
      const base = MusicPlaybackSettings(
        songFadeEnabled: false,
        volumeFadeEnabled: false,
      );
      final player = MusicPlayer.forTesting(settings: base);
      expect(player.playbackSettings, base);

      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(mode: base.mode.next),
      );
      expect(player.playbackSettings.mode, MusicPlaybackMode.repeatOne);
      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(
          mode: player.playbackSettings.mode.next,
        ),
      );
      expect(player.playbackSettings.mode, MusicPlaybackMode.shuffle);
      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(mode: MusicPlaybackMode.list),
      );
      expect(player.playbackSettings.mode, MusicPlaybackMode.list);

      const saved = MusicPlaybackSettings(
        mode: MusicPlaybackMode.shuffle,
        playbackRate: 1.5,
        songFadeEnabled: false,
        volumeFadeEnabled: true,
        volume: 0.35,
      );
      await player.updatePlaybackSettings(saved);
      expect(
        MusicLibraryStore.instance.playbackSettingsConfig(),
        saved.toMap(),
      );

      final restored = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      await restored.restore();
      await _settle();
      expect(restored.playbackSettings, saved);
      expect(restored.current, isNull);
      expect(host.calls, isEmpty);
    },
  );

  test(
    'repeat one replays the same track on completion while manual next advances',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          mode: MusicPlaybackMode.repeatOne,
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final t0 = _track(temp, 'r0', durationMs: 30000, addedAt: 1);
      final t1 = _track(temp, 'r1', durationMs: 30000, addedAt: 2);
      await player.playQueue([t0, t1], 0);
      await _settle();
      expect(player.current?.id, t0.id);

      host.calls.clear();
      await host.emit('completed', true);
      await _wait();
      expect(player.current?.id, t0.id);
      expect(player.playing, isTrue);
      expect(host.callsOf('seek'), isNotEmpty);
      expect(host.callsOf('play'), isNotEmpty);
      expect((host.callsOf('seek').last.arguments as Map)['positionMs'], 0);

      // 第二次自然播完仍重播当前曲目。
      host.calls.clear();
      await host.emit('completed', true);
      await _wait();
      expect(player.current?.id, t0.id);
      expect(player.playing, isTrue);

      // 手动下一首仍按列表前进。
      await player.next();
      await _settle();
      expect(player.current?.id, t1.id);
      expect(player.hasNext, isFalse);
      await player.stop();
      await _settle();
    },
  );

  test(
    'shuffle visits every queued track before repeating and supports previous history',
    () async {
      final tracks = [
        for (var i = 0; i < 4; i++)
          _track(temp, 's$i', durationMs: 30000, addedAt: i + 1),
      ];
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          mode: MusicPlaybackMode.shuffle,
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
        random: math.Random(7),
      );
      await player.playQueue(tracks, 0);
      await _settle();
      expect(player.hasPrevious, isFalse);
      expect(player.hasNext, isTrue);

      final visited = <String>[player.current!.id];
      for (var i = 0; i < tracks.length - 1; i++) {
        await player.next();
        await _settle();
        visited.add(player.current!.id);
      }
      // 随机袋：除当前曲目外的全部曲目在重复前各出现一次。
      expect(visited.toSet(), tracks.map((track) => track.id).toSet());
      expect(visited, hasLength(tracks.length));
      expect(player.hasPrevious, isTrue);

      // 上一首沿随机历史回退。
      final expectedPrevious = visited[visited.length - 2];
      await player.previous();
      await _settle();
      expect(player.current?.id, expectedPrevious);

      // 再次下一首不会原地重复。
      await player.next();
      await _settle();
      expect(player.current?.id, isNot(expectedPrevious));

      // 单曲队列随机模式没有下一首/上一首。
      final single = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          mode: MusicPlaybackMode.shuffle,
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      await single.playQueue([tracks.first], 0);
      await _settle();
      expect(single.hasNext, isFalse);
      expect(single.hasPrevious, isFalse);
      await single.next();
      await _settle();
      expect(single.current?.id, tracks.first.id);

      await player.stop();
      await single.stop();
      await _settle();
    },
  );

  test(
    'shuffle completion picks a random next track and repeat stops after single track',
    () async {
      final tracks = [
        for (var i = 0; i < 3; i++)
          _track(temp, 'c$i', durationMs: 30000, addedAt: i + 1),
      ];
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          mode: MusicPlaybackMode.shuffle,
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
        random: math.Random(3),
      );
      await player.playQueue(tracks, 0);
      await _settle();
      final first = player.current!.id;
      await host.emit('completed', true);
      await _wait();
      expect(player.current?.id, isNot(first));
      expect(tracks.map((t) => t.id), contains(player.current?.id));
      await player.stop();
      await _settle();

      final single = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          mode: MusicPlaybackMode.repeatOne,
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      await single.playQueue([tracks.first], 0);
      await _settle();
      await host.emit('completed', true);
      await _wait();
      expect(single.current?.id, tracks.first.id);
      expect(single.playing, isTrue);
      await single.stop();
      await _settle();
    },
  );

  test(
    'song fade-in ramps volume from zero before play and reaches target',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(),
      );
      final track = _track(temp, 'fadein', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();

      final initialCalls = host.calls.toList();
      final firstVolumeIndex = initialCalls.indexWhere(
        (call) => call.method == 'setVolume',
      );
      final playIndex = initialCalls.indexWhere(
        (call) => call.method == 'play',
      );
      expect(firstVolumeIndex, greaterThanOrEqualTo(0));
      expect(firstVolumeIndex, lessThan(playIndex));
      expect((initialCalls[firstVolumeIndex].arguments as Map)['volume'], 0.0);

      await _wait(kMusicSongFadeInDuration.inMilliseconds + 100);
      final volumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(volumes.first, 0.0);
      expect(volumes.last, 1.0);
      expect(volumes.any((value) => value > 0 && value < 1), isTrue);
      for (var i = 1; i < volumes.length; i++) {
        expect(volumes[i], greaterThanOrEqualTo(volumes[i - 1] - 1e-9));
      }

      // stop 同样先渐出到 0，再 pause/dispose。
      host.calls.clear();
      await player.stop();
      await _settle();
      final stopVolumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(stopVolumes, isNotEmpty);
      expect(stopVolumes.last, 0.0);
      final stopMethods = [for (final call in host.calls) call.method];
      expect(
        stopMethods.lastIndexOf('setVolume'),
        lessThan(stopMethods.indexOf('pause')),
      );
      expect(player.playing, isFalse);
    },
  );

  test(
    'pause fades out before pausing and resume fades in again from zero',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(),
      );
      final track = _track(temp, 'fadepause', durationMs: 30000);
      await player.playQueue([track], 0);
      await _wait(kMusicSongFadeInDuration.inMilliseconds + 100);
      expect(player.playing, isTrue);

      host.calls.clear();
      await player.pause();
      await _settle();
      expect(player.playing, isFalse);
      final pauseVolumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(pauseVolumes.length, greaterThan(1));
      expect(pauseVolumes.last, 0.0);
      for (var i = 1; i < pauseVolumes.length; i++) {
        expect(pauseVolumes[i], lessThanOrEqualTo(pauseVolumes[i - 1] + 1e-9));
      }
      final pauseMethods = [for (final call in host.calls) call.method];
      expect(
        pauseMethods.lastIndexOf('setVolume'),
        lessThan(pauseMethods.indexOf('pause')),
      );

      host.calls.clear();
      await player.resume();
      await _wait(120);
      final resumeVolumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(resumeVolumes.first, 0.0);
      expect(resumeVolumes.any((value) => value > 0 && value < 1), isTrue);
      expect(
        host.calls.indexWhere((call) => call.method == 'setVolume'),
        lessThan(host.calls.indexWhere((call) => call.method == 'play')),
      );
      await _wait(kMusicSongFadeInDuration.inMilliseconds + 100);
      final finalVolumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(finalVolumes.last, 1.0);
      await player.stop();
      await _settle();
    },
  );

  test(
    'volume changes fade smoothly when enabled and jump when disabled',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: true,
        ),
      );
      final track = _track(temp, 'vol', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();
      expect(player.playbackSettings.volume, 1.0);

      host.calls.clear();
      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(volume: 0.4),
      );
      await _wait(kMusicVolumeFadeDuration.inMilliseconds + 120);
      final fadeVolumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(fadeVolumes.length, greaterThan(1));
      expect(fadeVolumes.last, 0.4);
      expect(fadeVolumes.any((value) => value > 0.4 && value < 1.0), isTrue);
      for (var i = 1; i < fadeVolumes.length; i++) {
        expect(fadeVolumes[i], lessThanOrEqualTo(fadeVolumes[i - 1] + 1e-9));
      }
      expect(player.playbackSettings.volume, 0.4);
      expect(
        MusicLibraryStore.instance.playbackSettingsConfig()?['volume'],
        0.4,
      );

      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(volumeFadeEnabled: false),
      );
      host.calls.clear();
      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(volume: 0.7),
      );
      final jumpVolumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(jumpVolumes, [0.7]);
      await player.stop();
      await _settle();
    },
  );

  test(
    'disabling fades jumps back to target volume and fades off stays instant',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(),
      );
      final track = _track(temp, 'toggle-fade', durationMs: 30000);
      await player.playQueue([track], 0);
      // 歌曲渐入途中关闭 → 立即补到目标音量。
      await _wait(60);
      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(songFadeEnabled: false),
      );
      await _settle();
      final volumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(volumes.last, 1.0);

      host.calls.clear();
      await player.pause();
      await _settle();
      expect(player.playing, isFalse);
      expect(host.callsOf('setVolume'), isEmpty);
      await player.stop();
      await _settle();
    },
  );
  test(
    'track switch fades out the old track before creating and fading in the new one',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(),
      );
      final t0 = _track(temp, 'sw0', durationMs: 30000, addedAt: 1);
      final t1 = _track(temp, 'sw1', durationMs: 30000, addedAt: 2);
      await player.playQueue([t0, t1], 0);
      await _wait(kMusicSongFadeInDuration.inMilliseconds + 100);
      expect(player.current?.id, t0.id);

      host.calls.clear();
      final switching = player.next();
      await _wait(80);
      // 旧曲渐出期间尚未创建新播放器。
      expect(host.callsOf('create'), isEmpty);
      await switching;
      expect(player.current?.id, t1.id);

      final createIndex = host.calls.indexWhere(
        (call) => call.method == 'create',
      );
      expect(createIndex, greaterThan(0));
      final beforeCreate = host.calls.sublist(0, createIndex);
      expect(beforeCreate.any((call) => call.method == 'dispose'), isTrue);
      final outVolumes = [
        for (final call in beforeCreate.where((c) => c.method == 'setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(outVolumes.length, greaterThan(1));
      expect(outVolumes.last, 0.0);
      for (var i = 1; i < outVolumes.length; i++) {
        expect(outVolumes[i], lessThanOrEqualTo(outVolumes[i - 1] + 1e-9));
      }

      await _wait(kMusicSongFadeInDuration.inMilliseconds + 120);
      final afterCreate = host.calls.sublist(createIndex);
      final inVolumes = [
        for (final call in afterCreate.where((c) => c.method == 'setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(inVolumes.first, 0.0);
      expect(inVolumes.last, 1.0);
      expect(inVolumes.any((value) => value > 0 && value < 1), isTrue);
      await player.stop();
      await _settle();
    },
  );
  test(
    'pause during track-switch fade-out aborts switch and keeps old index/player consistent',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(),
      );
      final t0 = _track(temp, 'pa0', durationMs: 30000, addedAt: 1);
      final t1 = _track(temp, 'pa1', durationMs: 30000, addedAt: 2);
      await player.playQueue([t0, t1], 0);
      await _wait(kMusicSongFadeInDuration.inMilliseconds + 100);
      host.calls.clear();

      final switching = player.next();
      await _wait(70);
      await player.pause();
      await switching;
      await _settle();
      expect(player.current?.id, t0.id);
      expect(player.queue.map((track) => track.id), [t0.id, t1.id]);
      expect(player.playing, isFalse);
      expect(host.callsOf('create'), isEmpty);

      await player.resume();
      await _wait(60);
      expect(player.current?.id, t0.id);
      expect(player.playing, isTrue);
      expect(host.callsOf('create'), isEmpty);
      await player.stop();
      await _settle();
    },
  );

  test(
    'double next in shuffle serializes transitions without duplicate history or skipped bag entries',
    () async {
      final tracks = [
        for (var i = 0; i < 4; i++)
          _track(temp, 'dn$i', durationMs: 30000, addedAt: i + 1),
      ];
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          mode: MusicPlaybackMode.shuffle,
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
        random: math.Random(11),
      );
      await player.playQueue(tracks, 0);
      await _settle();
      final first = player.next();
      final second = player.next();
      await Future.wait([first, second]);
      await _settle();

      final afterTwo = player.current!.id;
      expect(afterTwo, isNot(tracks.first.id));
      expect(player.hasPrevious, isTrue);
      await player.previous();
      await _settle();
      final middle = player.current!.id;
      expect(middle, isNot(tracks.first.id));
      expect(middle, isNot(afterTwo));
      await player.previous();
      await _settle();
      expect(player.current?.id, tracks.first.id);
      await player.stop();
      await _settle();
    },
  );

  test(
    'volume change during pause fade-out keeps the fade to zero and updates target',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(),
      );
      final track = _track(temp, 'volpause', durationMs: 30000);
      await player.playQueue([track], 0);
      await _wait(kMusicSongFadeInDuration.inMilliseconds + 100);
      host.calls.clear();

      final pausing = player.pause();
      await _wait(70);
      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(volume: 0.4),
      );
      await pausing;
      await _settle();
      expect(player.playing, isFalse);
      final volumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(volumes.length, greaterThan(1));
      expect(volumes.last, 0.0);
      for (var i = 1; i < volumes.length; i++) {
        expect(volumes[i], lessThanOrEqualTo(volumes[i - 1] + 1e-9));
      }
      expect(player.playbackSettings.volume, 0.4);
      expect(
        MusicLibraryStore.instance.playbackSettingsConfig()?['volume'],
        0.4,
      );
      await player.stop();
      await _settle();
    },
  );

  test(
    'transient playing=false while playWhenReady stays true does not cut fade-in ramp',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(),
      );
      final track = _track(temp, 'buffering', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();
      await _wait(70);
      await host.emit('playing', false);
      await _wait(kMusicSongFadeInDuration.inMilliseconds + 120);
      final volumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(volumes.any((value) => value > 0 && value < 1), isTrue);
      expect(volumes.last, 1.0);
      await player.stop();
      await _settle();
    },
  );

  test(
    'stopIfTrack superseded during fade still removes the deleted track from queue',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(),
      );
      final t0 = _track(temp, 'del0', durationMs: 30000, addedAt: 1);
      final t1 = _track(temp, 'del1', durationMs: 30000, addedAt: 2);
      await player.playQueue([t0, t1], 0);
      await _wait(kMusicSongFadeInDuration.inMilliseconds + 100);
      host.calls.clear();

      final removal = player.stopIfTrack(t0.id);
      await _wait(60);
      await player.pause();
      await removal;
      await _settle();
      expect(player.queue.map((track) => track.id), [t1.id]);
      expect(player.current, isNull);
      expect(player.playing, isFalse);
    },
  );

  test(
    'changing play mode refreshes foreground notification prev/next capability',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final t0 = _track(temp, 'fg0', durationMs: 30000, addedAt: 1);
      final t1 = _track(temp, 'fg1', durationMs: 30000, addedAt: 2);
      await player.playQueue([t0, t1], 1);
      await _settle();
      host.calls.clear();
      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(mode: MusicPlaybackMode.shuffle),
      );
      await _settle();
      final foreground = host.callsOf('startListenForeground');
      expect(foreground, isNotEmpty);
      final lastArgs = foreground.last.arguments as Map;
      expect(lastArgs['hasNext'], isTrue);
      expect(lastArgs['hasPrev'], isFalse);
      await player.stop();
      await _settle();
    },
  );
  test(
    'changing playback rate applies live without restarting and persists',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'rate-live', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();
      expect(player.playing, isTrue);
      expect(player.playbackSettings.playbackRate, 1.0);

      var notifications = 0;
      player.addListener(() => notifications++);
      host.calls.clear();

      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(playbackRate: 1.5),
      );
      await _settle();

      expect(player.playbackSettings.playbackRate, 1.5);
      expect(player.playing, isTrue);
      expect(player.current?.id, track.id);
      expect(host.callsOf('create'), isEmpty);
      expect(host.callsOf('pause'), isEmpty);
      expect(host.callsOf('seek'), isEmpty);
      final rateCall = host.callsOf('setRate').single;
      expect((rateCall.arguments as Map)['rate'], 1.5);
      expect(notifications, greaterThan(0));
      final foreground = host.callsOf('startListenForeground');
      expect(foreground, isNotEmpty);
      final fgArgs = foreground.last.arguments as Map;
      expect(fgArgs['speed'], 1.5);
      expect(fgArgs['music'], isTrue);
      expect(
        MusicLibraryStore.instance.playbackSettingsConfig()?['playbackRate'],
        1.5,
      );

      // 切到下一首新建播放器时保持当前倍速。
      final t1 = _track(temp, 'rate-live-2', durationMs: 30000, addedAt: 2);
      await player.playQueue([track, t1], 0);
      await _settle();
      host.calls.clear();
      await player.next();
      await _settle();
      expect(player.current?.id, t1.id);
      final loadRate = host.callsOf('setRate').single;
      expect((loadRate.arguments as Map)['rate'], 1.5);
      final methods = [for (final call in host.calls) call.method];
      expect(methods.indexOf('create'), lessThan(methods.indexOf('setRate')));
      expect(methods.indexOf('setRate'), lessThan(methods.indexOf('play')));
      await player.stop();
      await _settle();
    },
  );

  test(
    'saved playback rate is applied when a new player loads after restore',
    () async {
      final writer = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'rate-restore', durationMs: 30000);
      await writer.playQueue([track], 0);
      await _settle();
      await writer.updatePlaybackSettings(
        writer.playbackSettings.copyWith(playbackRate: 1.75),
      );
      await writer.stop();
      await _settle();
      await Hive.box<dynamic>(
        MusicLibraryStore.boxName,
      ).put('track:${track.id}', track.toMap());

      final restored = MusicPlayer.forTesting();
      await restored.restore();
      await _settle();
      expect(restored.playbackSettings.playbackRate, 1.75);
      expect(restored.current?.id, track.id);
      expect(restored.playing, isFalse);

      host.calls.clear();
      await restored.toggle();
      await _settle();
      expect(restored.playing, isTrue);
      final rateCall = host.callsOf('setRate').single;
      expect((rateCall.arguments as Map)['rate'], 1.75);
      final foreground = host.callsOf('startListenForeground');
      expect((foreground.last.arguments as Map)['speed'], 1.75);
      await restored.stop();
      await _settle();
    },
  );

  test(
    'playback rate update failure rolls back without interrupting playback',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'rate-fail', durationMs: 30000);
      host.failSetRate = true;
      await player.playQueue([track], 0);
      await _settle();
      expect(player.playing, isTrue);
      expect(player.error, isNull);
      expect(host.callsOf('setRate'), hasLength(1));

      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(playbackRate: 1.5),
      );
      await _settle();
      // 下发失败回滚到原倍速，界面与媒体卡片不虚报新倍速。
      expect(player.playbackSettings.playbackRate, 1.0);
      expect(player.playing, isTrue);
      expect(player.error, isNull);
      expect(host.callsOf('setRate'), hasLength(2));
      expect(
        (host.callsOf('startListenForeground').last.arguments as Map)['speed'],
        1.0,
      );

      host.failSetRate = false;
      host.calls.clear();
      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(playbackRate: 1.25),
      );
      await _settle();
      expect(player.playbackSettings.playbackRate, 1.25);
      expect((host.lastCall('setRate').arguments as Map)['rate'], 1.25);
      expect(
        (host.callsOf('startListenForeground').last.arguments as Map)['speed'],
        1.25,
      );
      expect(player.playing, isTrue);
      await player.stop();
      await _settle();
    },
  );

  test(
    'failed rate on load advertises actual 1x and retries via same value or resume',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          playbackRate: 1.5,
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'rate-load-fail', durationMs: 30000);
      host.failSetRate = true;
      await player.playQueue([track], 0);
      await _settle();
      expect(player.playing, isTrue);
      expect(player.error, isNull);
      expect(player.playbackSettings.playbackRate, 1.5);
      expect((host.callsOf('setRate').single.arguments as Map)['rate'], 1.5);
      expect(
        (host.callsOf('startListenForeground').last.arguments as Map)['speed'],
        1.0,
      );

      // 再次提交同值可重试下发并恢复媒体卡片倍速。
      host.failSetRate = false;
      host.calls.clear();
      await player.updatePlaybackSettings(player.playbackSettings);
      await _settle();
      expect(player.playbackSettings.playbackRate, 1.5);
      expect((host.callsOf('setRate').single.arguments as Map)['rate'], 1.5);
      expect(
        (host.callsOf('startListenForeground').last.arguments as Map)['speed'],
        1.5,
      );
      await player.stop();
      await _settle();

      // 加载失败后恢复播放同样会重试未生效的倍速。
      final second = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          playbackRate: 1.75,
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track2 = _track(temp, 'rate-resume-fail', durationMs: 30000);
      host.failSetRate = true;
      await second.playQueue([track2], 0);
      await _settle();
      expect(
        (host.callsOf('startListenForeground').last.arguments as Map)['speed'],
        1.0,
      );
      host.calls.clear();
      host.failSetRate = false;
      await second.toggle();
      await _settle();
      expect(second.playing, isFalse);
      await second.toggle();
      await _settle();
      expect(second.playing, isTrue);
      expect((host.callsOf('setRate').single.arguments as Map)['rate'], 1.75);
      expect(
        (host.callsOf('startListenForeground').last.arguments as Map)['speed'],
        1.75,
      );
      await second.stop();
      await _settle();
    },
  );

  test(
    'same rate update is a no-op and paused rate change applies before resume',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'rate-paused', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();
      var notifications = 0;
      player.addListener(() => notifications++);
      host.calls.clear();

      await player.updatePlaybackSettings(player.playbackSettings);
      await _settle();
      expect(host.calls, isEmpty);
      expect(notifications, 0);

      await player.pause();
      await _settle();
      expect(player.playing, isFalse);
      host.calls.clear();
      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(playbackRate: 1.25),
      );
      await _settle();
      expect(player.playbackSettings.playbackRate, 1.25);
      expect(player.playing, isFalse);
      expect((host.callsOf('setRate').single.arguments as Map)['rate'], 1.25);
      expect(
        (host.callsOf('startListenForeground').last.arguments as Map)['speed'],
        1.25,
      );

      host.calls.clear();
      await player.toggle();
      await _settle();
      expect(player.playing, isTrue);
      expect(host.callsOf('setRate'), isEmpty);
      expect(
        (host.callsOf('startListenForeground').last.arguments as Map)['speed'],
        1.25,
      );
      await player.stop();
      await _settle();
    },
  );

  test(
    'linux MPRIS rate and volume settings normalize and update playback',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(
        () => debugDefaultTargetPlatformOverride = TargetPlatform.android,
      );
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'rate-mpris', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();
      final owner =
          (host.lastCall('startListenForeground').arguments as Map)['owner']
              as String;
      host.calls.clear();

      final rateResult = await PlatformChannels.notify(
        _nativeChannel,
        'onMediaSetting',
        {'owner': owner, 'property': 'Rate', 'value': 1.5},
      );
      await _settle();
      expect(rateResult, 1.5);
      expect(player.playbackSettings.playbackRate, 1.5);
      expect((host.lastCall('setRate').arguments as Map)['rate'], 1.5);
      expect(
        (host.callsOf('startListenForeground').last.arguments as Map)['speed'],
        1.5,
      );

      final clamped = await PlatformChannels.notify(
        _nativeChannel,
        'onMediaSetting',
        {'owner': owner, 'property': 'Rate', 'value': 99},
      );
      await _settle();
      expect(clamped, 3.0);
      expect(player.playbackSettings.playbackRate, 3.0);
      expect((host.lastCall('setRate').arguments as Map)['rate'], 3.0);

      final volumeResult = await PlatformChannels.notify(
        _nativeChannel,
        'onMediaSetting',
        {'owner': owner, 'property': 'Volume', 'value': 0.25},
      );
      await _settle();
      expect(volumeResult, 0.25);
      expect(player.playbackSettings.volume, 0.25);
      expect((host.callsOf('setVolume').last.arguments as Map)['volume'], 0.25);

      final volumeClamp = await PlatformChannels.notify(
        _nativeChannel,
        'onMediaSetting',
        {'owner': owner, 'property': 'Volume', 'value': 2},
      );
      await _settle();
      expect(volumeClamp, 1.0);
      expect(player.playbackSettings.volume, 1.0);
      await player.stop();
      await _settle();
    },
  );

  test(
    'rate change during player creation waits for create and applies latest rate',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'rate-creating', durationMs: 30000);
      final gate = Completer<void>();
      host.createGate = gate;
      final loading = player.playQueue([track], 0);
      await _settle();
      expect(player.current?.id, track.id);
      expect(player.playing, isFalse);
      host.calls.clear();

      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(playbackRate: 1.5),
      );
      await _settle();
      expect(player.playbackSettings.playbackRate, 1.5);
      expect(host.callsOf('setRate'), isEmpty);

      host.createGate = null;
      gate.complete();
      await loading;
      await _settle();
      expect(player.playing, isTrue);
      expect(player.playbackSettings.playbackRate, 1.5);
      expect((host.callsOf('setRate').single.arguments as Map)['rate'], 1.5);
      expect(
        (host.callsOf('startListenForeground').last.arguments as Map)['speed'],
        1.5,
      );
      await player.stop();
      await _settle();
    },
  );

  test('player normalizes directly constructed initial settings rate', () {
    final player = MusicPlayer.forTesting(
      settings: const MusicPlaybackSettings(playbackRate: 99),
    );
    expect(player.playbackSettings.playbackRate, 3.0);
  });

  test(
    'playing, next, previous and resume record recently played order',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final t0 = _track(temp, 'recent-0', durationMs: 30000, addedAt: 1);
      final t1 = _track(temp, 'recent-1', durationMs: 30000, addedAt: 2);
      await player.playQueue([t0, t1], 0);
      await _settle();
      expect(MusicLibraryStore.instance.recentPlayedIds(), [t0.id]);

      await player.next();
      await _settle();
      expect(MusicLibraryStore.instance.recentPlayedIds(), [t1.id, t0.id]);

      await player.previous();
      await _settle();
      expect(MusicLibraryStore.instance.recentPlayedIds(), [t0.id, t1.id]);

      await player.pause();
      await _settle();
      await player.toggle();
      await _settle();
      expect(player.playing, isTrue);
      expect(MusicLibraryStore.instance.recentPlayedIds(), [t0.id, t1.id]);
      await player.stop();
      await _settle();
    },
  );

  test(
    'restore records recent only on playback and failed play is not recorded',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'recent-restore', durationMs: 30000);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.putAll({
        'track:${track.id}': track.toMap(),
        'state:playback': {
          'queueIds': [track.id],
          'index': 0,
          'positionMs': 0,
        },
      });
      await player.restore();
      await _settle();
      expect(player.current?.id, track.id);
      expect(MusicLibraryStore.instance.recentPlayedIds(), isEmpty);

      await player.toggle();
      await _settle();
      expect(player.playing, isTrue);
      expect(MusicLibraryStore.instance.recentPlayedIds(), [track.id]);
      await player.stop();
      await _settle();

      host.failPlay = true;
      final failing = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      await failing.playQueue([
        _track(temp, 'recent-fail', durationMs: 30000),
      ], 0);
      await _settle();
      expect(failing.error, isNotNull);
      expect(MusicLibraryStore.instance.recentPlayedIds(), [track.id]);
      host.failPlay = false;
    },
  );

  test(
    'recent recording does not block playback and failure is harmless',
    () async {
      final gate = Completer<void>();
      final slowStore = _SlowRecentStore(gate: gate.future);
      final player = MusicPlayer.forTesting(
        library: slowStore,
        settings: const MusicPlaybackSettings(),
      );
      final track = _track(temp, 'recent-slow', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();
      expect(player.playing, isTrue);
      expect(player.error, isNull);
      expect(host.callsOf('play'), isNotEmpty);
      expect(host.callsOf('startListenForeground'), isNotEmpty);
      expect(slowStore.calls, 1);
      expect(slowStore.completed, isFalse);

      // 最近播放写入被阻塞时，歌曲渐入与媒体会话照常完成。
      await _wait(kMusicSongFadeInDuration.inMilliseconds + 120);
      final volumes = [
        for (final call in host.callsOf('setVolume'))
          (call.arguments as Map)['volume'] as double,
      ];
      expect(volumes.last, 1.0);
      expect(player.playing, isTrue);

      gate.complete();
      await _settle();
      expect(slowStore.completed, isTrue);
      await player.stop();
      await _settle();

      final throwing = _SlowRecentStore(error: StateError('disk full'));
      final second = MusicPlayer.forTesting(
        library: throwing,
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track2 = _track(temp, 'recent-throw', durationMs: 30000);
      await second.playQueue([track2], 0);
      await _settle();
      expect(throwing.calls, 1);
      expect(second.playing, isTrue);
      expect(second.error, isNull);
      await second.stop();
      await _settle();
    },
  );

  test(
    'completion auto-advance records next track and repeat-one keeps order',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final t0 = _track(temp, 'recent-auto0', durationMs: 30000, addedAt: 1);
      final t1 = _track(temp, 'recent-auto1', durationMs: 30000, addedAt: 2);
      await player.playQueue([t0, t1], 0);
      await _settle();
      expect(MusicLibraryStore.instance.recentPlayedIds(), [t0.id]);

      await host.emit('completed', true);
      await _settle();
      expect(player.current?.id, t1.id);
      expect(MusicLibraryStore.instance.recentPlayedIds(), [t1.id, t0.id]);

      await player.updatePlaybackSettings(
        player.playbackSettings.copyWith(mode: MusicPlaybackMode.repeatOne),
      );
      await _settle();
      await host.emit('completed', true);
      await _settle();
      expect(player.current?.id, t1.id);
      expect(player.playing, isTrue);
      expect(MusicLibraryStore.instance.recentPlayedIds(), [t1.id, t0.id]);
      await player.stop();
      await _settle();
    },
  );

  test(
    'custom sleep timer counts down and stops playback when elapsed',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'sleep-duration', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();
      expect(player.playing, isTrue);

      player.setSleepTimerFor(const Duration(seconds: 2));
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.duration);
      expect(player.sleepTimer.value.remaining, const Duration(seconds: 2));
      await _wait(1100);
      final mid = player.sleepTimer.value;
      expect(mid.mode, MusicSleepTimerMode.duration);
      expect(mid.remaining.inMilliseconds, greaterThan(300));
      expect(mid.remaining.inMilliseconds, lessThanOrEqualTo(1000));
      expect(player.playing, isTrue);

      await _wait(1200);
      await _settle();
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.off);
      expect(player.playing, isFalse);
      expect(player.current?.id, track.id);
      expect(player.queue.map((item) => item.id), [track.id]);
      final state = await MusicLibraryStore.instance.playbackState();
      expect(state?.queueIds, [track.id]);
      expect(state?.positionMs, 0);
    },
  );

  test(
    'sleep timer end-of-track stops after current track and overrides repeat one',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          mode: MusicPlaybackMode.repeatOne,
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final t0 = _track(temp, 'sleep-end0', durationMs: 30000, addedAt: 1);
      final t1 = _track(temp, 'sleep-end1', durationMs: 30000, addedAt: 2);
      await player.playQueue([t0, t1], 0);
      await _settle();
      player.setSleepTimerAfterCurrentTrack();
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.endOfTrack);
      host.calls.clear();

      await host.emit('completed', true);
      await _wait();
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.off);
      expect(player.current?.id, t0.id);
      expect(player.playing, isFalse);
      expect(host.callsOf('create'), isEmpty);
      expect(host.callsOf('pause'), isNotEmpty);
      expect(host.callsOf('dispose'), isNotEmpty);

      // 关闭后仍可重新播放，且已不再受旧定时器影响。
      await player.toggle();
      await _settle();
      expect(player.current?.id, t0.id);
      expect(player.playing, isTrue);
      await player.stop();
      await _settle();
    },
  );

  test(
    'end-of-track sleep timer follows manual track switch and stops after that track',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final t0 = _track(temp, 'sleep-next0', durationMs: 30000, addedAt: 1);
      final t1 = _track(temp, 'sleep-next1', durationMs: 30000, addedAt: 2);
      await player.playQueue([t0, t1], 0);
      await _settle();
      player.setSleepTimerAfterCurrentTrack();
      await player.next();
      await _settle();
      expect(player.current?.id, t1.id);
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.endOfTrack);

      await host.emit('completed', true);
      await _wait();
      expect(player.current?.id, t1.id);
      expect(player.playing, isFalse);
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.off);
    },
  );

  test(
    'sleep timer expiry with song fades enabled wins over completed during fade-out',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          mode: MusicPlaybackMode.repeatOne,
        ),
      );
      final track = _track(temp, 'sleep-fade', durationMs: 30000);
      await player.playQueue([track], 0);
      await _wait(kMusicSongFadeInDuration.inMilliseconds + 120);
      expect(player.playing, isTrue);
      expect(host.callsOf('create'), hasLength(1));

      player.setSleepTimerFor(const Duration(milliseconds: 80));
      await _wait(120);
      // 渐出尚未结束就收到自然完成事件：不能被单曲循环重新起播或切歌。
      await host.emit('completed', true);
      await _wait(kMusicSongFadeOutDuration.inMilliseconds + 180);

      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.off);
      expect(player.current?.id, track.id);
      expect(player.queue.map((item) => item.id), [track.id]);
      expect(player.playing, isFalse);
      expect(host.callsOf('create'), hasLength(1));
      expect(host.callsOf('pause'), isNotEmpty);
      expect(host.callsOf('dispose'), isNotEmpty);
    },
  );

  test(
    'sleep timer expiry while paused clears timer and preserves position',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'sleep-paused', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();
      await player.seek(const Duration(seconds: 12));
      await player.pause();
      await _settle();
      expect(player.playing, isFalse);
      expect(player.position, const Duration(seconds: 12));

      player.setSleepTimerFor(const Duration(milliseconds: 80));
      await _wait(220);

      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.off);
      expect(player.playing, isFalse);
      expect(player.current?.id, track.id);
      expect(player.position, const Duration(seconds: 12));
      final state = await MusicLibraryStore.instance.playbackState();
      expect(state?.positionMs, 12000);
      await player.stop();
      await _settle();
    },
  );

  test(
    'sleep timer expiry with restored queue and no player keeps pending position',
    () async {
      final player = MusicPlayer.forTesting();
      final track = _track(temp, 'sleep-restored', durationMs: 180000);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.putAll({
        'track:${track.id}': track.toMap(),
        'state:playback': {
          'queueIds': [track.id],
          'index': 0,
          'positionMs': 13000,
        },
      });
      await player.restore();
      await _settle();
      expect(player.current?.id, track.id);
      expect(player.position, const Duration(milliseconds: 13000));

      player.setSleepTimerFor(const Duration(milliseconds: 80));
      await _wait(220);

      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.off);
      expect(player.playing, isFalse);
      expect(player.position, const Duration(milliseconds: 13000));
      expect(host.calls, isEmpty);

      await player.toggle();
      await _settle();
      final createArgs = host.lastCall('create').arguments as Map;
      expect(createArgs['startPositionMs'], 13000);
      expect(player.playing, isTrue);
      await player.stop();
      await _settle();
    },
  );

  test(
    'replacing a custom sleep timer invalidates the previous deadline',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'sleep-replace', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();

      player.setSleepTimerFor(const Duration(milliseconds: 80));
      player.setSleepTimerAfterCurrentTrack();
      await _wait(200);

      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.endOfTrack);
      expect(player.playing, isTrue);
      expect(player.current?.id, track.id);
      player.cancelSleepTimer();
      await player.stop();
      await _settle();
    },
  );

  test(
    'stopIfTrack cancels an active sleep timer for the current track',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'sleep-delete', durationMs: 30000);
      await player.playQueue([track], 0);
      await _settle();
      player.setSleepTimerFor(const Duration(minutes: 5));
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.duration);

      await player.stopIfTrack(track.id);
      await _settle();

      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.off);
      expect(player.current, isNull);
      expect(player.queue, isEmpty);
      expect(player.playing, isFalse);
    },
  );

  test(
    'sleep timer can be replaced/cancelled and manual stop clears it',
    () async {
      final player = MusicPlayer.forTesting(
        settings: const MusicPlaybackSettings(
          songFadeEnabled: false,
          volumeFadeEnabled: false,
        ),
      );
      final track = _track(temp, 'sleep-cancel', durationMs: 30000);
      player.setSleepTimerAfterCurrentTrack();
      player.setSleepTimerFor(const Duration(minutes: 5));
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.duration);
      player.setSleepTimerAfterCurrentTrack();
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.endOfTrack);
      player.cancelSleepTimer();
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.off);

      await player.playQueue([track], 0);
      await _settle();
      player.setSleepTimerFor(const Duration(minutes: 5));
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.duration);
      await player.stop();
      await _settle();
      expect(player.sleepTimer.value.mode, MusicSleepTimerMode.off);
      expect(player.playing, isFalse);
    },
  );
}

Future<void> _wait([int milliseconds = 40]) async {
  await Future<void>.delayed(Duration(milliseconds: milliseconds));
  await _settle();
}

List<int> _recordNotifications() {
  final notifications = <int>[];
  void listener() => notifications.add(notifications.length + 1);
  MusicPlayer.instance.addListener(listener);
  addTearDown(() => MusicPlayer.instance.removeListener(listener));
  return notifications;
}

MusicTrack _track(
  Directory directory,
  String id, {
  String? title,
  String artist = '',
  String album = '',
  int durationMs = 0,
  int addedAt = 0,
  String coverPath = '',
}) {
  final fileName = '$id.mp3';
  return MusicTrack(
    id: id,
    title: title ?? '歌曲$id',
    artist: artist,
    album: album,
    filePath: p.join(directory.path, 'music', fileName),
    sourceName: fileName,
    sizeBytes: 1024,
    addedAt: addedAt,
    durationMs: durationMs,
    coverPath: coverPath,
  );
}

Future<void> _settle() => pumpEventQueue(times: 10);

class _SlowRecentStore extends MusicLibraryStore {
  _SlowRecentStore({this.gate, this.error});

  final Future<void>? gate;
  final Object? error;
  int calls = 0;
  bool completed = false;

  @override
  Future<void> recordRecentPlayed(String trackId) async {
    calls++;
    final pending = gate;
    if (pending != null) await pending;
    if (error != null) throw error!;
    completed = true;
  }
}

class _NativeHost {
  _NativeHost(this._events);

  final StreamController<dynamic> _events;
  final List<MethodCall> calls = <MethodCall>[];

  bool failCreate = false;
  bool failPlay = false;
  bool failSetRate = false;
  Completer<void>? createGate;
  int createAttempts = 0;
  int? currentPlayerId;
  PlatformException? createError;
  PlatformException? playError;

  Iterable<MethodCall> callsOf(String method) =>
      calls.where((call) => call.method == method);

  MethodCall lastCall(String method) =>
      calls.lastWhere((call) => call.method == method);

  Future<dynamic> invoke(String channel, String method, dynamic args) async {
    final call = MethodCall(method, args);
    calls.add(call);
    if (channel == _audioFxChannel) {
      switch (method) {
        case 'probe':
          return <String, dynamic>{
            'available': true,
            'bands': <Map<String, dynamic>>[
              {'index': 0, 'centerHz': 60.0, 'minMb': -1500, 'maxMb': 1500},
              {'index': 1, 'centerHz': 230.0, 'minMb': -1500, 'maxMb': 1500},
              {'index': 2, 'centerHz': 910.0, 'minMb': -1500, 'maxMb': 1500},
              {'index': 3, 'centerHz': 3600.0, 'minMb': -1500, 'maxMb': 1500},
              {'index': 4, 'centerHz': 14000.0, 'minMb': -1500, 'maxMb': 1500},
            ],
          };
        case 'apply':
          return true;
        default:
          return null;
      }
    }
    if (channel != _nativeChannel) return null;
    switch (method) {
      case 'create':
        createAttempts++;
        if (createGate != null) {
          await createGate!.future;
        }
        if (failCreate) {
          throw createError ??
              PlatformException(
                code: 'mock_create_failed',
                message: 'create failed',
              );
        }
        final playerId = _playerIdCounter++;
        final textureId = _textureIdCounter++;
        currentPlayerId = playerId;
        scheduleMicrotask(() {
          if (!_events.isClosed) {
            _events.add({
              'playerId': playerId,
              'type': 'created',
              'value': textureId,
            });
          }
        });
        return <String, dynamic>{'playerId': playerId};
      case 'play':
        final id = (args as Map)['id'] as int;
        if (failPlay) {
          throw playError ??
              PlatformException(
                code: 'mock_play_failed',
                message: 'play failed',
              );
        }
        _playingEvent(id, true);
        return null;
      case 'pause':
        final id = (args as Map)['id'] as int;
        _playingEvent(id, false);
        return null;
      case 'setRate':
        if (failSetRate) {
          throw PlatformException(
            code: 'mock_set_rate_failed',
            message: 'setRate failed',
          );
        }
        return null;
      default:
        return null;
    }
  }

  void _playingEvent(int playerId, bool playing) {
    if (_events.isClosed) return;
    _events.add({'playerId': playerId, 'type': 'playing', 'value': playing});
  }

  Future<void> emit(String type, Object? value, {int? playerId}) async {
    final id = playerId ?? currentPlayerId;
    if (id == null) {
      fail('No player has been created yet');
    }
    _events.add({'playerId': id, 'type': type, 'value': value});
    await _settle();
  }
}
