import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/services/music_audio_fx.dart';
import 'package:fqapp/services/music_library_store.dart';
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

class _NativeHost {
  _NativeHost(this._events);

  final StreamController<dynamic> _events;
  final List<MethodCall> calls = <MethodCall>[];

  bool failCreate = false;
  bool failPlay = false;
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
