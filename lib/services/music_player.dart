import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'app_log.dart';
import 'music_audio_fx.dart';
import 'music_library_store.dart';
import 'music_playback_settings.dart';
import 'music_sleep_timer.dart';
import 'native_player.dart';

enum _VolumeRampKind { songFadeIn, songFadeOut, volume }

enum _RateApplyOutcome { applied, failed, stale }

/// Local-music transport. Deliberately independent from the audiobook
/// controller: `NativePlayer` accepts a plain `file://` URI with an empty key,
/// so the book/chapter model is not needed here.
///
/// Music and audiobooks share one media session, so playback is mutually
/// exclusive through the existing `NativePlayer.beforePlay` gate.
class MusicPlayer extends ChangeNotifier {
  MusicPlayer._({
    MusicPlaybackSettings initialSettings = const MusicPlaybackSettings(),
    math.Random? random,
    MusicLibraryStore? store,
  }) : _settings = initialSettings.copyWith(
         playbackRate: initialSettings.playbackRate,
         volume: initialSettings.volume,
       ),
       _audibleVolume = normalizeMusicVolume(initialSettings.volume),
       _storeOverride = store,
       _random = random ?? math.Random();

  static final MusicPlayer instance = MusicPlayer._();

  /// Creates an isolated player for tests; the app uses [instance].
  ///
  /// 默认关闭渐入渐出以保持非渐变用例的确定性；需要验证渐变时显式传入
  /// `settings: const MusicPlaybackSettings()`（生产默认值）。
  @visibleForTesting
  factory MusicPlayer.forTesting({
    MusicPlaybackSettings settings = const MusicPlaybackSettings(
      songFadeEnabled: false,
      volumeFadeEnabled: false,
    ),
    math.Random? random,
    MusicLibraryStore? library,
  }) =>
      MusicPlayer._(initialSettings: settings, random: random, store: library);

  final String _owner = NativePlayer.allocateRemoteOwner();
  final MusicLibraryStore? _storeOverride;

  MusicLibraryStore get _store => _storeOverride ?? MusicLibraryStore.instance;

  NativePlayer? _player;
  List<MusicTrack> _queue = const <MusicTrack>[];
  int _index = -1;
  int _generation = 0;
  int _lastPositionSecond = -1;
  bool _completedHandled = false;
  bool _restored = false;
  bool _playingSynced = false;
  bool _durationSynced = false;
  Duration _pendingPosition = Duration.zero;
  Timer? _stateTimer;
  Timer? _seekSaveTimer;
  Object? _error;

  /// 定时关闭状态；自定义时长每秒倒计时，到点/播完当前曲后停止播放。
  final ValueNotifier<MusicSleepTimerState> sleepTimer =
      ValueNotifier<MusicSleepTimerState>(const MusicSleepTimerState.off());
  Timer? _sleepDeadlineTimer;
  Timer? _sleepTickTimer;
  Stopwatch? _sleepStopwatch;
  int _sleepGeneration = 0;
  bool _sleepStopPending = false;

  MusicPlaybackSettings _settings;
  double _audibleVolume;
  // 当前播放器已确认生效的倍速；null 表示尚未成功下发（如加载时 setRate 失败）。
  double? _appliedRate;
  int _rateEpoch = 0;
  final math.Random _random;
  final List<int> _shuffleBag = <int>[];
  final List<int> _shuffleHistory = <int>[];
  int _actionEpoch = 0;
  int _rampEpoch = 0;
  Timer? _rampTimer;
  Completer<void>? _rampCompleter;
  _VolumeRampKind? _rampKind;
  Future<void>? _navigationFuture;

  /// 高频位置通知（每个原生 position 事件，约 200ms）；不触发
  /// [notifyListeners]。
  final ValueNotifier<Duration> positionTick = ValueNotifier<Duration>(
    Duration.zero,
  );

  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];

  void _setPositionTick(Duration value) {
    if (positionTick.value != value) {
      positionTick.value = value;
    }
  }

  List<MusicTrack> get queue => _queue;
  MusicTrack? get current =>
      _index >= 0 && _index < _queue.length ? _queue[_index] : null;
  Object? get error => _error;

  /// 当前播放设置（模式、倍速、渐入渐出开关、应用内音量）。
  MusicPlaybackSettings get playbackSettings => _settings;

  /// Playback intent follows `playWhenReady` so the UI, [toggle] and the media
  /// notification agree even while the player is buffering.
  bool get playing => _player?.playWhenReady ?? false;
  bool get hasPrevious {
    if (_settings.mode == MusicPlaybackMode.shuffle) {
      return _shuffleHistory.isNotEmpty;
    }
    return _index > 0;
  }

  bool get hasNext {
    if (_index < 0 || _index >= _queue.length) return false;
    if (_settings.mode == MusicPlaybackMode.shuffle) return _queue.length > 1;
    return _index + 1 < _queue.length;
  }

  Duration get position => _player?.position ?? _pendingPosition;
  Duration get duration {
    final known = _player?.duration ?? Duration.zero;
    if (known > Duration.zero) return known;
    final track = current;
    return track == null || track.durationMs <= 0
        ? Duration.zero
        : Duration(milliseconds: track.durationMs);
  }

  /// 设定「播完当前曲目后停止播放」（覆盖已有定时关闭/倒计时）。
  void setSleepTimerAfterCurrentTrack() {
    _clearSleepTimerTimers();
    sleepTimer.value = const MusicSleepTimerState.endOfTrack();
  }

  /// 设定自定义时长后停止播放（覆盖已有定时关闭/倒计时）。
  ///
  /// 倒计时统一使用单调 [Stopwatch]，不受系统时钟跳变/校准影响。
  void setSleepTimerFor(Duration duration) {
    _clearSleepTimerTimers();
    final safe = duration <= Duration.zero
        ? const Duration(milliseconds: 1)
        : duration;
    final generation = _sleepGeneration;
    final stopwatch = Stopwatch()..start();
    _sleepStopwatch = stopwatch;
    sleepTimer.value = MusicSleepTimerState.duration(remaining: safe);
    _sleepTickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (generation != _sleepGeneration ||
          sleepTimer.value.mode != MusicSleepTimerMode.duration) {
        return;
      }
      final remaining = safe - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        _handleDurationSleepTimerElapsed(generation);
        return;
      }
      sleepTimer.value = MusicSleepTimerState.duration(remaining: remaining);
    });
    _sleepDeadlineTimer = Timer(
      safe,
      () => _handleDurationSleepTimerElapsed(generation),
    );
  }

  /// 取消定时关闭并释放计时器（幂等）。
  void cancelSleepTimer() {
    _clearSleepTimerTimers();
    if (sleepTimer.value.mode != MusicSleepTimerMode.off) {
      sleepTimer.value = const MusicSleepTimerState.off();
    }
  }

  void _clearSleepTimerTimers() {
    _sleepGeneration++;
    _sleepDeadlineTimer?.cancel();
    _sleepDeadlineTimer = null;
    _sleepTickTimer?.cancel();
    _sleepTickTimer = null;
    _sleepStopwatch?.stop();
    _sleepStopwatch = null;
  }

  void _setSleepTimerOff() {
    _clearSleepTimerTimers();
    if (sleepTimer.value.mode != MusicSleepTimerMode.off) {
      sleepTimer.value = const MusicSleepTimerState.off();
    }
  }

  void _handleDurationSleepTimerElapsed(int generation) {
    if (generation != _sleepGeneration ||
        sleepTimer.value.mode != MusicSleepTimerMode.duration) {
      return;
    }
    _setSleepTimerOff();
    // 已暂停或无播放器时只需清除定时，不改写已暂停/已恢复的播放进度。
    if (_player == null || !playing) return;
    _sleepStopPending = true;
    unawaited(
      _stopPlayback(fadeOut: true).whenComplete(() {
        _sleepStopPending = false;
      }),
    );
  }

  Future<_RateApplyOutcome> _pushPlaybackRate(
    NativePlayer player,
    double rate,
  ) async {
    final epoch = ++_rateEpoch;
    try {
      await player.setRate(rate);
    } catch (error) {
      if (!identical(_player, player) || epoch != _rateEpoch) {
        return _RateApplyOutcome.stale;
      }
      AppLog.w('music', '设置倍速失败: $error');
      return _RateApplyOutcome.failed;
    }
    if (!identical(_player, player) || epoch != _rateEpoch) {
      return _RateApplyOutcome.stale;
    }
    _appliedRate = rate;
    return _RateApplyOutcome.applied;
  }

  /// 媒体会话/系统卡片应展示的实际倍速：尚未成功下发时退回原生默认 1.0×。
  double get _effectivePlaybackRate => _player == null
      ? _settings.playbackRate
      : (_appliedRate ?? kMusicPlaybackRateDefault);

  Future<void> updatePlaybackSettings(MusicPlaybackSettings rawSettings) async {
    final settings = rawSettings.copyWith(
      playbackRate: rawSettings.playbackRate,
      volume: rawSettings.volume,
    );
    final previous = _settings;
    final player = _player;
    if (settings == previous) {
      if (player == null ||
          !player.isCreated ||
          _appliedRate == settings.playbackRate) {
        return;
      }
      // 上次倍速下发未确认（加载/调节失败）时，再次提交同值可重试。
      final outcome = await _pushPlaybackRate(player, settings.playbackRate);
      if (outcome == _RateApplyOutcome.applied) {
        unawaited(_syncForeground());
      }
      return;
    }
    final modeChanged = settings.mode != previous.mode;
    final rateChanged = settings.playbackRate != previous.playbackRate;
    final volumeChanged = settings.volume != previous.volume;
    final volumeFadeDisabled =
        previous.volumeFadeEnabled && !settings.volumeFadeEnabled;
    final songFadeDisabled =
        previous.songFadeEnabled && !settings.songFadeEnabled;
    _settings = settings;
    if (modeChanged) _resetShuffleState();
    final songFadeOutActive =
        _rampKind == _VolumeRampKind.songFadeOut && _rampTimer != null;
    if (!songFadeOutActive) {
      if (volumeChanged) {
        if (player != null && player.playWhenReady) {
          if (settings.volumeFadeEnabled) {
            unawaited(
              _rampVolumeTo(
                player: player,
                generation: _generation,
                target: settings.volume,
                duration: kMusicVolumeFadeDuration,
                kind: _VolumeRampKind.volume,
              ),
            );
          } else {
            _cancelVolumeRamp();
            _applyVolumeToPlayer(player, settings.volume);
          }
        } else if (player != null) {
          _cancelVolumeRamp();
          _applyVolumeToPlayer(player, settings.volume);
        } else {
          _audibleVolume = settings.volume;
        }
      } else if (volumeFadeDisabled &&
          _rampKind == _VolumeRampKind.volume &&
          _rampTimer != null) {
        _cancelVolumeRamp();
        if (player != null) _applyVolumeToPlayer(player, settings.volume);
      } else if (songFadeDisabled &&
          _rampKind == _VolumeRampKind.songFadeIn &&
          _rampTimer != null) {
        _cancelVolumeRamp();
        if (player != null) _applyVolumeToPlayer(player, settings.volume);
      }
    }
    notifyListeners();
    if ((modeChanged || rateChanged) && player != null) {
      unawaited(_syncForeground());
    }
    if (rateChanged && player != null && player.isCreated) {
      final outcome = await _pushPlaybackRate(player, settings.playbackRate);
      if (outcome == _RateApplyOutcome.applied) {
        unawaited(_syncForeground());
      } else if (outcome == _RateApplyOutcome.failed &&
          identical(_player, player) &&
          _settings.playbackRate == settings.playbackRate) {
        // 下发失败时回滚倍速，保持设置/界面/媒体卡片与实际播放一致。
        _settings = _settings.copyWith(playbackRate: previous.playbackRate);
        notifyListeners();
        unawaited(_syncForeground());
      }
    }
    await _persistSettings();
  }

  Future<void> _recordRecentPlayback(MusicTrack track) async {
    try {
      await _store.recordRecentPlayed(track.id);
    } catch (error) {
      AppLog.w('music', '记录最近播放失败: $error');
    }
  }

  Future<void> _persistSettings() async {
    try {
      await _store.savePlaybackSettingsConfig(_settings.toMap());
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  Future<void> playQueue(List<MusicTrack> tracks, int index) async {
    if (tracks.isEmpty) return;
    _queue = List<MusicTrack>.unmodifiable(tracks);
    _resetShuffleState();
    await _load(index.clamp(0, _queue.length - 1));
  }

  /// Restores the last queue and position without starting playback, so the
  /// player bar can offer "continue" after a cold start.
  Future<void> restore() async {
    if (_restored || _player != null) return;
    _restored = true;
    final state = await _store.playbackState();
    var settingsChanged = false;
    try {
      final stored = _store.playbackSettingsConfig();
      if (stored != null) {
        final loaded = MusicPlaybackSettings.fromMap(stored);
        if (loaded != _settings) {
          _settings = loaded;
          _audibleVolume = loaded.volume;
          settingsChanged = true;
        }
      }
    } catch (_) {
      // 读取配置失败保持当前设置。
    }
    if (state == null || state.queueIds.isEmpty) {
      if (settingsChanged) notifyListeners();
      return;
    }
    _resetShuffleState();
    final byId = <String, MusicTrack>{
      for (final track in _store.tracks()) track.id: track,
    };
    final queue = <MusicTrack>[for (final id in state.queueIds) ?byId[id]];
    if (queue.isEmpty) return;
    _queue = List<MusicTrack>.unmodifiable(queue);
    // Re-locate the saved track by id: ids that no longer exist were filtered
    // out, so the stored numeric index may point at a different track.
    final savedId = state.index >= 0 && state.index < state.queueIds.length
        ? state.queueIds[state.index]
        : null;
    var mapped = savedId == null
        ? -1
        : queue.indexWhere((track) => track.id == savedId);
    if (mapped < 0) mapped = state.index.clamp(0, queue.length - 1);
    _index = mapped;
    _pendingPosition = Duration(
      milliseconds: state.positionMs < 0 ? 0 : state.positionMs,
    );
    _setPositionTick(_pendingPosition);
    _completedHandled = false;
    notifyListeners();
  }

  Future<void> toggle() async {
    final player = _player;
    if (player == null) {
      if (_queue.isNotEmpty) {
        await _load(
          _index >= 0 && _index < _queue.length ? _index : 0,
          startMs: _pendingPosition.inMilliseconds,
        );
      }
      return;
    }
    if (player.playWhenReady) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> resume() async {
    final player = _player;
    if (player == null) return;
    final generation = _generation;
    final actionEpoch = ++_actionEpoch;
    _cancelVolumeRamp();
    try {
      if (_appliedRate != _settings.playbackRate) {
        await _pushPlaybackRate(player, _settings.playbackRate);
        if (generation != _generation || actionEpoch != _actionEpoch) return;
      }
      final knownDuration = duration;
      final atEnd =
          _completedHandled ||
          player.completed ||
          (knownDuration > Duration.zero &&
              position >= knownDuration - const Duration(milliseconds: 500));
      if (atEnd) {
        await player.seek(Duration.zero);
        if (generation != _generation || actionEpoch != _actionEpoch) return;
        _pendingPosition = Duration.zero;
        _setPositionTick(Duration.zero);
        _lastPositionSecond = -1;
      }
      _completedHandled = false;
      _preparePlaybackVolume(player);
      await player.play();
      if (generation != _generation || actionEpoch != _actionEpoch) return;
      final track = current;
      if (track != null) {
        // 最近播放写入不阻塞起播/渐入/媒体会话；失败只记日志。
        unawaited(_recordRecentPlayback(track));
      }
      _error = null;
      _installRemoteHandler();
      _startStateTimer();
      _startSongFadeIn(player, generation);
      await _syncForeground();
    } catch (error) {
      if (generation != _generation || actionEpoch != _actionEpoch) return;
      _error = error;
      AppLog.w('music', '继续播放失败: $error');
      if (player.position > Duration.zero) {
        _pendingPosition = player.position;
      }
      await _releasePlayer();
    }
    if (generation != _generation || actionEpoch != _actionEpoch) return;
    notifyListeners();
  }

  Future<void> pause() async {
    final player = _player;
    final generation = _generation;
    final actionEpoch = ++_actionEpoch;
    if (player != null) {
      if (_settings.songFadeEnabled &&
          player.playWhenReady &&
          _audibleVolume > 0.001) {
        await _rampVolumeTo(
          player: player,
          generation: generation,
          target: 0.0,
          duration: kMusicSongFadeOutDuration,
          kind: _VolumeRampKind.songFadeOut,
        );
        if (actionEpoch != _actionEpoch ||
            generation != _generation ||
            !identical(_player, player)) {
          return;
        }
      } else {
        _cancelVolumeRamp();
        if (!identical(_player, player)) return;
      }
      try {
        await player.pause();
      } catch (error) {
        _error = error;
        AppLog.w('music', '暂停失败: $error');
      }
      if (actionEpoch != _actionEpoch ||
          generation != _generation ||
          !identical(_player, player)) {
        return;
      }
    }
    _cancelVolumeRamp();
    await _saveState();
    await _syncForeground();
    notifyListeners();
  }

  Future<void> next() => _runNavigation(_next);

  Future<void> previous() => _runNavigation(_previous);

  Future<void> _runNavigation(Future<void> Function() action) async {
    final pending = _navigationFuture;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {
        // 前一次切歌已自行吞错；继续执行本次导航。
      }
    }
    final future = action();
    _navigationFuture = future;
    try {
      await future;
    } finally {
      if (identical(_navigationFuture, future)) _navigationFuture = null;
    }
  }

  Future<void> _next() async {
    if (!hasNext) return;
    if (_settings.mode == MusicPlaybackMode.shuffle) {
      final target = _nextShuffleIndex();
      if (target == null) return;
      _pushShuffleHistory(_index);
      await _load(target);
      return;
    }
    await _load(_index + 1);
  }

  Future<void> _previous() async {
    if (!hasPrevious) return;
    if (_settings.mode == MusicPlaybackMode.shuffle) {
      final target = _shuffleHistory.removeLast();
      await _load(target);
      return;
    }
    await _load(_index - 1);
  }

  Future<void> seek(Duration position) async {
    final target = position < Duration.zero ? Duration.zero : position;
    final player = _player;
    if (player == null) {
      _pendingPosition = target;
      _setPositionTick(target);
      notifyListeners();
      return;
    }
    final generation = _generation;
    try {
      await player.seek(target);
    } catch (error) {
      if (generation != _generation) return;
      _error = error;
      AppLog.w('music', '跳转失败: $error');
      notifyListeners();
      return;
    }
    if (generation != _generation) return;
    _pendingPosition = target;
    _setPositionTick(target);
    _completedHandled = false;
    notifyListeners();
    _scheduleSeekPersist(generation);
  }

  Future<void> stop() => _stopPlayback(fadeOut: true);

  Future<void> _stopPlayback({required bool fadeOut}) async {
    cancelSleepTimer();
    final actionEpoch = ++_actionEpoch;
    final halted = await _haltPlayer(
      fadeOut: fadeOut,
      actionEpoch: actionEpoch,
    );
    if (!halted) return;
    await _saveState();
    notifyListeners();
  }

  /// Releases the audio session when the current track is deleted.
  Future<void> stopIfTrack(String id) async {
    final index = _queue.indexWhere((track) => track.id == id);
    if (index < 0) return;
    if (current?.id == id) {
      final generation = _generation;
      final actionEpoch = ++_actionEpoch;
      final halted = await _haltPlayer(fadeOut: true, actionEpoch: actionEpoch);
      if (generation != _generation) {
        // 切歌/重新加载已接管：仍必须把删除曲目从队列移除并修正索引。
        final removedIndex = _queue.indexWhere((track) => track.id == id);
        if (removedIndex >= 0) {
          _queue = List<MusicTrack>.unmodifiable([
            for (final track in _queue)
              if (track.id != id) track,
          ]);
          if (_index > removedIndex) _index -= 1;
          if (_index >= _queue.length) _index = _queue.length - 1;
          _resetShuffleState();
          notifyListeners();
          await _saveState();
        }
        return;
      }
      if (!halted) {
        // 渐出期间被暂停/恢复等操作抢占 actionEpoch：当前播放器仍是被删
        // 曲目，直接完成暂停/回到起点/释放，避免留下幽灵会话。
        await _haltPlayer(fadeOut: false);
      }
      cancelSleepTimer();
      _queue = List<MusicTrack>.unmodifiable([
        for (final track in _queue)
          if (track.id != id) track,
      ]);
      _index = -1;
      _resetShuffleState();
      _pendingPosition = Duration.zero;
      _setPositionTick(Duration.zero);
      _completedHandled = false;
      notifyListeners();
      await _saveState();
      return;
    }
    _queue = List<MusicTrack>.unmodifiable([
      for (final track in _queue)
        if (track.id != id) track,
    ]);
    if (_index > index) _index -= 1;
    if (_index >= _queue.length) _index = _queue.length - 1;
    _resetShuffleState();
    notifyListeners();
    await _saveState();
  }

  void _resetShuffleState() {
    _shuffleBag.clear();
    _shuffleHistory.clear();
  }

  int? _nextShuffleIndex() {
    final count = _queue.length;
    if (count <= 1) return null;
    _shuffleBag.removeWhere((i) => i < 0 || i >= count || i == _index);
    if (_shuffleBag.isEmpty) {
      final candidates = <int>[
        for (var i = 0; i < count; i++)
          if (i != _index) i,
      ]..shuffle(_random);
      _shuffleBag.addAll(candidates);
    }
    if (_shuffleBag.isEmpty) return null;
    return _shuffleBag.removeAt(0);
  }

  void _pushShuffleHistory(int index) {
    if (index < 0 || index >= _queue.length) return;
    _shuffleHistory.add(index);
    if (_shuffleHistory.length > 100) {
      _shuffleHistory.removeAt(0);
    }
  }

  Future<void> _load(int index, {int startMs = 0}) async {
    if (index < 0 || index >= _queue.length) return;
    final track = _queue[index];
    if (startMs <= 0) {
      startMs = 0;
    } else if (track.durationMs > 0 && startMs >= track.durationMs - 1000) {
      // A saved position at (or within one second of) the end would open the
      // track already completed and never play.
      startMs = 0;
    }
    final previousPlayer = _player;
    final previousFinished =
        previousPlayer == null ||
        _completedHandled ||
        previousPlayer.completed ||
        !previousPlayer.playWhenReady;
    final actionEpoch = ++_actionEpoch;
    final generation = ++_generation;
    if (previousPlayer != null) {
      await _saveState();
      if (generation != _generation || actionEpoch != _actionEpoch) return;
    }
    if (previousPlayer != null &&
        !previousFinished &&
        _settings.songFadeEnabled &&
        _audibleVolume > 0.001) {
      await _rampVolumeTo(
        player: previousPlayer,
        generation: generation,
        target: 0.0,
        duration: kMusicSongFadeOutDuration,
        kind: _VolumeRampKind.songFadeOut,
      );
      if (generation != _generation || actionEpoch != _actionEpoch) return;
    } else {
      _cancelVolumeRamp();
      if (generation != _generation || actionEpoch != _actionEpoch) return;
    }

    // 旧曲渐出完成（且未被暂停/停止等后续操作打断）后才提交新曲目状态。
    _index = index;
    _error = null;
    _completedHandled = false;
    _lastPositionSecond = -1;
    _playingSynced = false;
    _durationSynced = false;
    _pendingPosition = Duration(milliseconds: startMs);
    _setPositionTick(_pendingPosition);
    notifyListeners();

    await _releasePlayer();
    if (generation != _generation || actionEpoch != _actionEpoch) return;

    final player = NativePlayer(audioOnly: true, musicFx: true);
    _player = player;
    _appliedRate = null;
    _bind(player, generation);
    try {
      await player.create(
        Uri.file(track.filePath).toString(),
        '',
        startMs: startMs > 0 ? startMs : null,
      );
      if (generation != _generation || actionEpoch != _actionEpoch) return;
      // 倍速是播放器实例级参数：每次新曲/重建播放器都要重新下发，
      // 失败时不阻断播放（退回默认 1.0×，恢复播放/再次选择同值/切歌可重试）。
      await _pushPlaybackRate(player, _settings.playbackRate);
      if (generation != _generation || actionEpoch != _actionEpoch) return;
      _preparePlaybackVolume(player);
      unawaited(MusicAudioFx.instance.attachSession());
      await player.play();
      if (generation != _generation || actionEpoch != _actionEpoch) return;
      _startSongFadeIn(player, generation);
      _error = null;
      _installRemoteHandler();
      _startStateTimer();
      // 最近播放写入与起播解耦：不阻塞渐入、媒体会话与状态保存，
      // 避免导入等串行存储操作进行时播放被拖延或静音。
      unawaited(_recordRecentPlayback(track));
      await _saveState();
      if (generation != _generation || actionEpoch != _actionEpoch) return;
      await _syncForeground();
      if (generation != _generation || actionEpoch != _actionEpoch) return;
    } catch (error) {
      if (generation != _generation) return;
      if (actionEpoch != _actionEpoch) {
        // 暂停/停止等后续操作已接管本次加载；若仍持有未就绪播放器则清理。
        if (identical(_player, player)) await _releasePlayer();
        return;
      }
      _error = error;
      AppLog.w('music', '播放失败 ${track.title}: $error');
      await _releasePlayer();
    }
    if (generation != _generation || actionEpoch != _actionEpoch) return;
    notifyListeners();
  }

  void _bind(NativePlayer player, int generation) {
    void add(Stream<dynamic> stream, void Function(dynamic event) handler) {
      _subscriptions.add(
        stream.listen((event) {
          if (generation == _generation && identical(_player, player)) {
            handler(event);
          }
        }),
      );
    }

    add(player.positionStream, (event) {
      final position = event as Duration;
      _setPositionTick(position);
      if (position.inSeconds == _lastPositionSecond) return;
      _lastPositionSecond = position.inSeconds;
      notifyListeners();
    });
    add(player.playingStream, (event) {
      final value = event == true;
      if (value) {
        if (!_playingSynced) {
          _playingSynced = true;
          unawaited(_syncForeground());
        }
      } else if (_playingSynced) {
        _playingSynced = false;
        if (!player.playWhenReady) _cancelVolumeRamp();
        unawaited(_saveState());
        unawaited(_syncForeground());
      } else if (!player.playWhenReady) {
        _cancelVolumeRamp();
      }
      notifyListeners();
    });
    add(player.durationStream, (event) {
      final track = current;
      final duration = event as Duration;
      if (track != null &&
          duration.inMilliseconds > 0 &&
          track.durationMs != duration.inMilliseconds) {
        unawaited(_store.updateDuration(track.id, duration.inMilliseconds));
      }
      if (duration > Duration.zero && !_durationSynced) {
        _durationSynced = true;
        unawaited(_syncForeground());
      }
      notifyListeners();
    });
    add(player.completedStream, (event) {
      if (event != true || _completedHandled) return;
      _completedHandled = true;
      unawaited(_handleCompleted(generation));
    });
    add(player.errorStream, (event) {
      _error = event;
      unawaited(_handlePlayerError(player, generation));
    });
  }

  Future<void> _handleCompleted(int generation) async {
    if (generation != _generation) return;
    if (_sleepStopPending) return;
    if (sleepTimer.value.mode == MusicSleepTimerMode.endOfTrack) {
      cancelSleepTimer();
      _sleepStopPending = true;
      try {
        await _stopPlayback(fadeOut: false);
      } finally {
        _sleepStopPending = false;
      }
      return;
    }
    if (_settings.mode == MusicPlaybackMode.repeatOne) {
      await resume();
      return;
    }
    if (hasNext) {
      await next();
      return;
    }
    final player = _player;
    if (player == null) return;
    _cancelVolumeRamp();
    try {
      await player.pause();
    } catch (error) {
      if (generation == _generation) AppLog.w('music', '暂停失败: $error');
    }
    if (generation != _generation) return;
    try {
      await player.seek(Duration.zero);
    } catch (error) {
      if (generation == _generation) AppLog.w('music', '回到起点失败: $error');
    }
    if (generation != _generation) return;
    _pendingPosition = Duration.zero;
    _setPositionTick(Duration.zero);
    _lastPositionSecond = -1;
    await _saveState();
    if (generation != _generation) return;
    await _syncForeground();
    notifyListeners();
  }

  Future<void> _handlePlayerError(NativePlayer player, int generation) async {
    if (generation != _generation || !identical(_player, player)) return;
    if (player.position > Duration.zero) {
      _pendingPosition = player.position;
    }
    await _releasePlayer();
    notifyListeners();
  }

  Future<bool> _haltPlayer({bool fadeOut = false, int? actionEpoch}) async {
    final player = _player;
    final generation = _generation;
    if (player != null) {
      if (fadeOut &&
          _settings.songFadeEnabled &&
          player.playWhenReady &&
          _audibleVolume > 0.001) {
        await _rampVolumeTo(
          player: player,
          generation: generation,
          target: 0.0,
          duration: kMusicSongFadeOutDuration,
          kind: _VolumeRampKind.songFadeOut,
        );
        if ((actionEpoch != null && actionEpoch != _actionEpoch) ||
            generation != _generation ||
            !identical(_player, player)) {
          return false;
        }
      } else {
        _cancelVolumeRamp();
        if (!identical(_player, player)) return false;
      }
      try {
        await player.pause();
      } catch (error) {
        AppLog.w('music', '暂停失败: $error');
      }
      if ((actionEpoch != null && actionEpoch != _actionEpoch) ||
          generation != _generation ||
          !identical(_player, player)) {
        return false;
      }
      try {
        await player.seek(Duration.zero);
      } catch (error) {
        AppLog.w('music', '回到起点失败: $error');
      }
    }
    if ((actionEpoch != null && actionEpoch != _actionEpoch) ||
        generation != _generation) {
      return false;
    }
    _cancelVolumeRamp();
    _pendingPosition = Duration.zero;
    _setPositionTick(Duration.zero);
    _lastPositionSecond = -1;
    _completedHandled = false;
    await _releasePlayer();
    // Only tear down the shared notification/session when this player still
    // owns it; an audiobook or video may have taken it over in the meantime.
    if (NativePlayer.ownsRemoteOwner(_owner)) {
      await NativePlayer.stopListenForeground(owner: _owner);
      NativePlayer.clearRemoteCommandHandler(owner: _owner);
    }
    return true;
  }

  void _cancelVolumeRamp() {
    _rampEpoch++;
    _rampTimer?.cancel();
    _rampTimer = null;
    _rampKind = null;
    final completer = _rampCompleter;
    _rampCompleter = null;
    if (completer != null && !completer.isCompleted) completer.complete();
  }

  void _applyVolumeToPlayer(NativePlayer player, double volume) {
    final next = volume.clamp(0.0, 1.0).toDouble();
    _audibleVolume = next;
    unawaited(player.setVolume(next).catchError((Object _) {}));
  }

  Future<void> _rampVolumeTo({
    required NativePlayer player,
    required int generation,
    required double target,
    required Duration duration,
    required _VolumeRampKind kind,
  }) {
    _cancelVolumeRamp();
    final to = target.clamp(0.0, 1.0).toDouble();
    final from = _audibleVolume;
    if (!identical(_player, player) || generation != _generation) {
      return Future<void>.value();
    }
    if (duration <= Duration.zero || (from - to).abs() < 0.001) {
      _applyVolumeToPlayer(player, to);
      return Future<void>.value();
    }
    final epoch = _rampEpoch;
    final completer = Completer<void>();
    _rampCompleter = completer;
    _rampKind = kind;
    final startedAt = DateTime.now();
    final totalMs = duration.inMilliseconds;
    _rampTimer = Timer.periodic(kMusicVolumeFadeStep, (timer) {
      if (epoch != _rampEpoch) {
        timer.cancel();
        return;
      }
      if (generation != _generation || !identical(_player, player)) {
        _cancelVolumeRamp();
        return;
      }
      final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
      final t = totalMs <= 0
          ? 1.0
          : (elapsedMs / totalMs).clamp(0.0, 1.0).toDouble();
      _applyVolumeToPlayer(player, from + (to - from) * t);
      if (t >= 1.0) {
        timer.cancel();
        if (identical(_rampTimer, timer)) _rampTimer = null;
        final pending = _rampCompleter;
        if (identical(pending, completer)) {
          _rampCompleter = null;
          _rampKind = null;
        }
        if (!completer.isCompleted) completer.complete();
      }
    });
    return completer.future;
  }

  /// 在 `player.play()` 前先把物理音量放到起点：启用歌曲渐入时从 0 开始，
  /// 否则直接使用当前目标音量，避免起播瞬间以默认满音量漏出一帧。
  void _preparePlaybackVolume(NativePlayer player) {
    _cancelVolumeRamp();
    _applyVolumeToPlayer(
      player,
      _settings.songFadeEnabled ? 0.0 : _settings.volume,
    );
  }

  void _startSongFadeIn(NativePlayer player, int generation) {
    if (!_settings.songFadeEnabled ||
        kMusicSongFadeInDuration <= Duration.zero) {
      _applyVolumeToPlayer(player, _settings.volume);
      return;
    }
    unawaited(
      _rampVolumeTo(
        player: player,
        generation: generation,
        target: _settings.volume,
        duration: kMusicSongFadeInDuration,
        kind: _VolumeRampKind.songFadeIn,
      ),
    );
  }

  Future<void> _saveState() async {
    if (_queue.isEmpty) {
      await _store.savePlaybackState(
        const MusicPlaybackState(queueIds: [], index: 0, positionMs: 0),
      );
      return;
    }
    final index = _index < 0
        ? 0
        : (_index >= _queue.length ? _queue.length - 1 : _index);
    await _store.savePlaybackState(
      MusicPlaybackState(
        queueIds: [for (final track in _queue) track.id],
        index: index,
        positionMs: position.inMilliseconds,
      ),
    );
  }

  void _startStateTimer() {
    _stopStateTimer();
    _stateTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(_saveState());
    });
  }

  void _stopStateTimer() {
    _stateTimer?.cancel();
    _stateTimer = null;
  }

  void _scheduleSeekPersist(int generation) {
    _seekSaveTimer?.cancel();
    _seekSaveTimer = Timer(const Duration(milliseconds: 150), () {
      _seekSaveTimer = null;
      if (generation != _generation) return;
      unawaited(_saveState());
      unawaited(_syncForeground());
    });
  }

  void _installRemoteHandler() {
    NativePlayer.setRemoteCommandHandler(
      owner: _owner,
      onAction: _handleRemoteAction,
      onSeek: (positionMs) =>
          unawaited(seek(Duration(milliseconds: positionMs))),
      onBecomingNoisy: () => unawaited(pause()),
      onSetting: _handleRemoteSetting,
    );
    NativePlayer.claimRemoteOwner(_owner);
  }

  /// Linux MPRIS 等桌面媒体控件的倍速/音量写入：校验规范化后应用到当前播放器。
  Future<double> _handleRemoteSetting(String property, double value) async {
    final player = _player;
    if (player == null) throw StateError('No player');
    if (property == 'Volume') {
      final normalized = normalizeMusicVolume(value);
      _cancelVolumeRamp();
      await player.setVolume(normalized);
      if (!identical(_player, player)) throw StateError('Stale player');
      _audibleVolume = normalized;
      final next = _settings.copyWith(volume: normalized);
      if (next != _settings) {
        _settings = next;
        notifyListeners();
        await _persistSettings();
      }
      return normalized;
    }
    final normalized = normalizeMusicPlaybackRate(value);
    final outcome = await _pushPlaybackRate(player, normalized);
    if (outcome == _RateApplyOutcome.stale) {
      throw StateError('Stale player');
    }
    if (outcome == _RateApplyOutcome.failed) {
      throw StateError('Failed to apply playback rate');
    }
    final next = _settings.copyWith(playbackRate: normalized);
    if (next != _settings) {
      _settings = next;
      notifyListeners();
      await _persistSettings();
    }
    unawaited(_syncForeground());
    return normalized;
  }

  void _handleRemoteAction(String action) {
    switch (action) {
      case 'play':
      case 'interruptionResume':
        unawaited(resume());
      case 'pause':
      case 'interruptionPause':
        unawaited(pause());
      case 'playPause':
        unawaited(toggle());
      case 'prev':
        unawaited(previous());
      case 'next':
        unawaited(next());
      case 'stop':
        unawaited(stop());
    }
  }

  Future<void> _syncForeground() async {
    final track = current;
    // The media session is shared with audiobooks/video. If another owner took
    // it over, leave the notification alone instead of replacing it.
    if (track == null || !NativePlayer.ownsRemoteOwner(_owner)) return;
    await NativePlayer.startListenForeground(
      title: track.title,
      episode: track.subtitle.isEmpty ? '本地音乐' : track.subtitle,
      chapterId: track.id,
      // 本地封面（导入时落盘的 covers/ 图片）走 file:// URI，原生侧只读应用
      // 私有目录；无封面时传空串，通知退回应用图标。
      coverUrl: track.coverPath.isEmpty
          ? ''
          : Uri.file(track.coverPath).toString(),
      playing: playing,
      hasPrev: hasPrevious,
      hasNext: hasNext,
      positionMs: position.inMilliseconds,
      durationMs: duration.inMilliseconds,
      speed: _effectivePlaybackRate,
      minimumRate: kMusicPlaybackRateMin,
      maximumRate: kMusicPlaybackRateMax,
      owner: _owner,
      music: true,
    );
  }

  Future<void> _releasePlayer() async {
    _cancelVolumeRamp();
    _audibleVolume = _settings.volume;
    _stopStateTimer();
    _seekSaveTimer?.cancel();
    _seekSaveTimer = null;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    final player = _player;
    _player = null;
    _appliedRate = null;
    _setPositionTick(_pendingPosition);
    if (player != null) {
      try {
        await player.dispose();
      } catch (error) {
        AppLog.w('music', '释放播放器失败: $error');
      }
    }
    try {
      await MusicAudioFx.instance.detach();
    } catch (error) {
      AppLog.w('music', '释放均衡器失败: $error');
    }
  }
}
