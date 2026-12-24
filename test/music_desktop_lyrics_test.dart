import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/music_appearance.dart';
import 'package:fqapp/services/music_desktop_lyrics.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_lyrics.dart';
import 'package:fqapp/services/music_lyrics_store.dart';
import 'package:fqapp/services/music_playback_settings.dart';
import 'package:fqapp/services/music_sleep_timer.dart';
import 'package:fqapp/services/music_player.dart';
import 'package:fqapp/services/platform_channel.dart';

Future<void> _flush() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

MusicTrack _track({
  String id = 't1',
  String title = '曲目一',
  String artist = '歌手',
  String album = '专辑',
  int durationMs = 0,
}) => MusicTrack(
  id: id,
  title: title,
  artist: artist,
  album: album,
  filePath: '/tmp/$id.mp3',
  sourceName: '$id.mp3',
  sizeBytes: 123,
  addedAt: 1,
  durationMs: durationMs,
);

LrcWord _word(int ms, String text) => LrcWord(
  timestamp: Duration(milliseconds: ms),
  text: text,
);

LrcLine _line(
  int ms,
  String text, {
  List<LrcWord> words = const <LrcWord>[],
  int? wordEndMs,
}) => LrcLine(
  timestamp: Duration(milliseconds: ms),
  text: text,
  words: words,
  wordEnd: wordEndMs == null ? null : Duration(milliseconds: wordEndMs),
);

class _FakeChannel extends AppMethodChannel {
  _FakeChannel() : super(kMusicDesktopLyricsChannel);

  final List<MethodCall> calls = <MethodCall>[];

  Object? supportedError;
  bool supportedResult = true;
  Object? hasPermissionError;
  bool hasPermission = true;
  Object? requestPermissionError;
  bool requestPermissionResult = true;
  Object? showError;
  bool showResult = true;
  Completer<void>? showGate;
  Completer<void>? showStarted;
  Object? updateError;
  bool updateResult = true;
  Object? hideError;

  int countOf(String method) =>
      calls.where((call) => call.method == method).length;

  List<String> get methods => [for (final call in calls) call.method];

  List<Map<String, dynamic>> payloadsFor(String method) =>
      <Map<String, dynamic>>[
        for (final call in calls)
          if (call.method == method && call.arguments is Map)
            Map<String, dynamic>.from(call.arguments as Map),
      ];

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    calls.add(MethodCall(method, arguments));
    switch (method) {
      case 'isSupported':
        if (supportedError != null) throw supportedError!;
        return supportedResult as T?;
      case 'hasPermission':
        if (hasPermissionError != null) throw hasPermissionError!;
        return hasPermission as T?;
      case 'requestPermission':
        if (requestPermissionError != null) throw requestPermissionError!;
        return requestPermissionResult as T?;
      case 'show':
        final started = showStarted;
        if (started != null && !started.isCompleted) started.complete();
        final gate = showGate;
        if (gate != null) await gate.future;
        if (showError != null) throw showError!;
        return showResult as T?;
      case 'update':
        if (updateError != null) throw updateError!;
        return updateResult as T?;
      case 'hide':
        if (hideError != null) throw hideError!;
        return true as T?;
      default:
        return null;
    }
  }
}

class _FakeEvents extends AppEventChannel {
  _FakeEvents() : super(kMusicDesktopLyricsEventsChannel) {
    _controller = StreamController<dynamic>.broadcast(
      onCancel: () {
        cancelCount++;
      },
    );
  }

  late final StreamController<dynamic> _controller;

  int listenCount = 0;
  int cancelCount = 0;
  Object? listenError;

  @override
  Stream<dynamic> receiveBroadcastStream([dynamic args]) {
    listenCount++;
    final error = listenError;
    if (error != null) throw error;
    return _controller.stream;
  }

  void add(dynamic event) => _controller.add(event);

  void addError(Object error) => _controller.addError(error);

  Future<void> close() async {
    if (!_controller.isClosed) await _controller.close();
  }
}

class _FakePlayer extends ChangeNotifier implements MusicPlayer {
  @override
  final ValueNotifier<MusicSleepTimerState> sleepTimer =
      ValueNotifier<MusicSleepTimerState>(const MusicSleepTimerState.off());

  @override
  void setSleepTimerAfterCurrentTrack() {
    sleepTimer.value = const MusicSleepTimerState.endOfTrack();
  }

  @override
  void setSleepTimerFor(Duration duration) {
    sleepTimer.value = MusicSleepTimerState.duration(remaining: duration);
  }

  @override
  void cancelSleepTimer() {
    sleepTimer.value = const MusicSleepTimerState.off();
  }

  MusicPlaybackSettings _playbackSettings = const MusicPlaybackSettings();
  final List<MusicPlaybackSettings> playbackSettingsUpdates =
      <MusicPlaybackSettings>[];

  @override
  MusicPlaybackSettings get playbackSettings => _playbackSettings;

  @override
  Future<void> updatePlaybackSettings(MusicPlaybackSettings settings) async {
    playbackSettingsUpdates.add(settings);
    _playbackSettings = settings;
    notifyListeners();
  }

  MusicTrack? _current;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _playing = false;

  @override
  final ValueNotifier<Duration> positionTick = ValueNotifier<Duration>(
    Duration.zero,
  );

  void setCurrent(MusicTrack? track, {Duration position = Duration.zero}) {
    _current = track;
    _position = position;
    positionTick.value = position;
    notifyListeners();
  }

  void setPosition(Duration position) {
    _position = position;
    positionTick.value = position;
    notifyListeners();
  }

  void setPlaying(bool playing) {
    _playing = playing;
    notifyListeners();
  }

  void setDuration(Duration duration) {
    _duration = duration;
    notifyListeners();
  }

  @override
  MusicTrack? get current => _current;

  @override
  List<MusicTrack> get queue =>
      _current == null ? const <MusicTrack>[] : <MusicTrack>[_current!];

  @override
  Duration get position => _position;

  @override
  Duration get duration => _duration > Duration.zero
      ? _duration
      : Duration(milliseconds: _current?.durationMs ?? 0);

  @override
  bool get playing => _playing;

  @override
  bool get hasPrevious => false;

  @override
  bool get hasNext => false;

  @override
  Object? get error => null;

  @override
  Future<void> playQueue(List<MusicTrack> tracks, int index) async {
    if (tracks.isEmpty) return;
    setCurrent(tracks[index.clamp(0, tracks.length - 1)]);
  }

  @override
  Future<void> restore() async {}

  @override
  Future<void> toggle() async => setPlaying(!_playing);

  @override
  Future<void> resume() async => setPlaying(true);

  @override
  Future<void> pause() async => setPlaying(false);

  @override
  Future<void> next() async {}

  @override
  Future<void> previous() async {}

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    positionTick.value = position;
    notifyListeners();
  }

  @override
  Future<void> stop() async => setPlaying(false);

  @override
  Future<void> stopIfTrack(String id) async {
    if (_current?.id != id) return;
    setCurrent(null);
  }

  @override
  void dispose() {
    positionTick.dispose();
    super.dispose();
  }
}

class _FakeLibrary extends MusicLibraryStore {
  Map<String, dynamic>? desktopLyrics;
  final List<Map<String, dynamic>> savedDesktopLyrics =
      <Map<String, dynamic>>[];
  Object? readError;
  Object? saveError;

  @override
  Map<String, dynamic>? desktopLyricsConfig() {
    if (readError != null) throw readError!;
    final current = desktopLyrics;
    return current == null ? null : Map<String, dynamic>.of(current);
  }

  @override
  Future<void> saveDesktopLyricsConfig(Map<String, dynamic> config) async {
    if (saveError != null) throw saveError!;
    savedDesktopLyrics.add(Map<String, dynamic>.of(config));
    desktopLyrics = Map<String, dynamic>.of(config);
  }
}

class _FakeLyricsStore extends MusicLyricsStore {
  _FakeLyricsStore({required super.library});

  final Map<String, LrcDocument?> documents = <String, LrcDocument?>{};
  final Map<String, Completer<void>> loadGates = <String, Completer<void>>{};
  final List<String> loadedTrackIds = <String>[];
  Object? loadError;

  @override
  Future<LrcDocument?> load(MusicTrack track) async {
    loadedTrackIds.add(track.id);
    final gate = loadGates[track.id];
    if (gate != null) await gate.future;
    if (loadError != null) throw loadError!;
    return documents[track.id];
  }
}

class _Harness {
  _Harness({Map<String, dynamic>? desktopLyrics}) {
    channel = _FakeChannel();
    events = _FakeEvents();
    player = _FakePlayer();
    library = _FakeLibrary();
    if (desktopLyrics != null) {
      library.desktopLyrics = Map<String, dynamic>.of(desktopLyrics);
    }
    lyricsStore = _FakeLyricsStore(library: library);
    appearance = MusicAppearanceStore(library: library);
    controller = MusicDesktopLyricsController(
      player: player,
      lyricsStore: lyricsStore,
      library: library,
      appearance: appearance,
      channel: channel,
      events: events,
    );
  }

  late final _FakeChannel channel;
  late final _FakeEvents events;
  late final _FakePlayer player;
  late final _FakeLibrary library;
  late final _FakeLyricsStore lyricsStore;
  late final MusicAppearanceStore appearance;
  late final MusicDesktopLyricsController controller;

  Future<void> dispose() async {
    controller.dispose();
    await _flush();
    await events.close();
    lyricsStore.dispose();
    appearance.dispose();
    player.dispose();
  }
}

_Harness _harness({Map<String, dynamic>? desktopLyrics}) {
  final harness = _Harness(desktopLyrics: desktopLyrics);
  addTearDown(harness.dispose);
  return harness;
}

void main() {
  group('payload construction', () {
    test(
      'payload emits non-empty timed lines with next-line end and track duration on last line',
      () {
        final track = _track(
          title: '晴天',
          artist: '周杰伦',
          album: '叶惠美',
          durationMs: 12000,
        );
        final doc = LrcDocument(
          lines: <LrcLine>[
            _line(1000, '   '),
            _line(2000, '第一行'),
            _line(5000, '第二行'),
          ],
        );
        final payload = buildDesktopLyricsPayload(
          document: doc,
          track: track,
          position: const Duration(milliseconds: 2600),
          playing: true,
          style: const MusicDesktopLyricsStyle(),
        );
        expect(payload['positionMs'], 2600);
        expect(payload['playing'], isTrue);
        expect(payload['mode'], 'panel');
        expect(payload['fallbackTitle'], '晴天');
        expect(payload['fallbackSubtitle'], '周杰伦 · 叶惠美');
        expect(payload['lines'], <Map<String, dynamic>>[
          <String, dynamic>{
            'timeMs': 2000,
            'endMs': 5000,
            'text': '第一行',
            'words': <Map<String, dynamic>>[],
          },
          <String, dynamic>{
            'timeMs': 5000,
            'endMs': 12000,
            'text': '第二行',
            'words': <Map<String, dynamic>>[],
          },
        ]);
        expect(payload['style'], <String, dynamic>{
          'baseColor': 0x8FFFFFFF,
          'highlightColor': 0xFFFFFFFF,
          'highlightEndColor': 0xFFFFFFFF,
          'fontSize': 20.0,
          'karaokeGradient': true,
          'lineCount': 2,
          'position': 'top',
          'statusBarWidthFraction': 0.6,
          'statusBarHorizontalOffset': 0.0,
          'statusBarVerticalOffset': 0.0,
        });
      },
    );

    test(
      'payload includes word timings, wordEnd and last-line end fallbacks',
      () {
        final track = _track(durationMs: 20000);
        final doc = LrcDocument(
          lines: <LrcLine>[
            _line(
              10000,
              'Hello world',
              words: <LrcWord>[_word(10000, 'Hello '), _word(10500, 'world')],
              wordEndMs: 13000,
            ),
            _line(
              15000,
              '中文',
              words: <LrcWord>[_word(15000, '中'), _word(15200, '文')],
            ),
          ],
        );
        final payload = buildDesktopLyricsPayload(
          document: doc,
          track: track,
          position: const Duration(milliseconds: 15500),
          playing: true,
          style: const MusicDesktopLyricsStyle(),
        );
        final lines = payload['lines'] as List<dynamic>;
        expect(lines.length, 2);
        expect(lines[0], <String, dynamic>{
          'timeMs': 10000,
          'endMs': 15000,
          'text': 'Hello world',
          'words': <Map<String, dynamic>>[
            <String, dynamic>{
              'startMs': 10000,
              'endMs': 10500,
              'text': 'Hello ',
            },
            <String, dynamic>{
              'startMs': 10500,
              'endMs': 13000,
              'text': 'world',
            },
          ],
        });
        expect(lines[1], <String, dynamic>{
          'timeMs': 15000,
          'endMs': 20000,
          'text': '中文',
          'words': <Map<String, dynamic>>[
            <String, dynamic>{'startMs': 15000, 'endMs': 15200, 'text': '中'},
            <String, dynamic>{'startMs': 15200, 'endMs': 20000, 'text': '文'},
          ],
        });
      },
    );

    test(
      'payload protects against duplicate timestamps, zero spans and early wordEnd',
      () {
        final doc = LrcDocument(
          lines: <LrcLine>[
            _line(
              1000,
              '同刻',
              words: <LrcWord>[_word(1000, '同'), _word(1000, '刻')],
            ),
            _line(1000, '重复'),
            _line(
              3000,
              '早终',
              words: <LrcWord>[_word(3000, '早终')],
              wordEndMs: 2900,
            ),
          ],
        );
        final payload = buildDesktopLyricsPayload(
          document: doc,
          track: _track(durationMs: 500),
          position: Duration.zero,
          playing: false,
          style: const MusicDesktopLyricsStyle(),
        );
        final lines = payload['lines'] as List<dynamic>;
        for (final raw in lines) {
          final line = raw as Map<String, dynamic>;
          final start = line['timeMs'] as int;
          expect(line['endMs'] as int, greaterThan(start));
          for (final rawWord in line['words'] as List<dynamic>) {
            final word = rawWord as Map<String, dynamic>;
            expect(word['endMs'] as int, greaterThan(word['startMs'] as int));
          }
        }
        final first = lines[0] as Map<String, dynamic>;
        expect(first['endMs'], 1000 + math.max(1200, 2 * 220));
        expect(first['words'], <Map<String, dynamic>>[
          <String, dynamic>{'startMs': 1000, 'endMs': 1100, 'text': '同'},
          <String, dynamic>{'startMs': 1000, 'endMs': 2200, 'text': '刻'},
        ]);
        final second = lines[1] as Map<String, dynamic>;
        expect(second['endMs'], 3000);
        final third = lines[2] as Map<String, dynamic>;
        expect(third['endMs'], 3000 + math.max(1200, 2 * 220));
        expect(third['words'], <Map<String, dynamic>>[
          <String, dynamic>{'startMs': 3000, 'endMs': 3100, 'text': '早终'},
        ]);
      },
    );

    test(
      'payload uses karaokeLineEnd charCount fallback and prefers track duration on the last line',
      () {
        final five = buildDesktopLyricsPayload(
          document: LrcDocument(lines: <LrcLine>[_line(3000, '一二三四五')]),
          track: _track(),
          position: Duration.zero,
          playing: false,
          style: const MusicDesktopLyricsStyle(),
        );
        expect((five['lines'] as List<dynamic>).single['endMs'], 3000 + 1200);
        final eight = buildDesktopLyricsPayload(
          document: LrcDocument(lines: <LrcLine>[_line(3000, '一二三四五六七八')]),
          track: _track(),
          position: Duration.zero,
          playing: false,
          style: const MusicDesktopLyricsStyle(),
        );
        expect(
          (eight['lines'] as List<dynamic>).single['endMs'],
          3000 + 8 * 220,
        );
        final wordEnd = buildDesktopLyricsPayload(
          document: LrcDocument(
            lines: <LrcLine>[_line(3000, '早', wordEndMs: 6000)],
          ),
          track: _track(),
          position: Duration.zero,
          playing: false,
          style: const MusicDesktopLyricsStyle(),
        );
        expect((wordEnd['lines'] as List<dynamic>).single['endMs'], 6000);
        final withTrack = buildDesktopLyricsPayload(
          document: LrcDocument(
            lines: <LrcLine>[_line(3000, '早', wordEndMs: 6000)],
          ),
          track: _track(durationMs: 9000),
          position: Duration.zero,
          playing: false,
          style: const MusicDesktopLyricsStyle(),
        );
        expect((withTrack['lines'] as List<dynamic>).single['endMs'], 9000);
      },
    );

    test('payload ignores blank, non-synced and empty documents', () {
      final track = _track(title: '无词', artist: '', album: '');
      final nullDoc = buildDesktopLyricsPayload(
        document: null,
        track: track,
        position: const Duration(milliseconds: 1234),
        playing: true,
        style: const MusicDesktopLyricsStyle(),
      );
      expect(nullDoc['lines'], isEmpty);
      expect(nullDoc['fallbackTitle'], '无词');
      expect(nullDoc['fallbackSubtitle'], '');
      expect(nullDoc['positionMs'], 1234);
      expect(nullDoc['playing'], isTrue);

      final nonSynced = LrcDocument(
        synced: false,
        lines: <LrcLine>[_line(0, '纯文本')],
      );
      final nonSyncedPayload = buildDesktopLyricsPayload(
        document: nonSynced,
        track: track,
        position: Duration.zero,
        playing: false,
        style: const MusicDesktopLyricsStyle(),
      );
      expect(nonSyncedPayload['lines'], isEmpty);
      expect(nonSyncedPayload['positionMs'], 0);
      expect(nonSyncedPayload['playing'], isFalse);

      final blankOnly = LrcDocument(lines: <LrcLine>[_line(0, '  ')]);
      final blankPayload = buildDesktopLyricsPayload(
        document: blankOnly,
        track: track,
        position: Duration.zero,
        playing: false,
        style: const MusicDesktopLyricsStyle(),
      );
      expect(blankPayload['lines'], isEmpty);

      final emptySynced = const LrcDocument(lines: <LrcLine>[]);
      final emptyPayload = buildDesktopLyricsPayload(
        document: emptySynced,
        track: null,
        position: const Duration(milliseconds: 50),
        playing: false,
        style: const MusicDesktopLyricsStyle(),
      );
      expect(emptyPayload['lines'], isEmpty);
      expect(emptyPayload['fallbackTitle'], '');
      expect(emptyPayload['fallbackSubtitle'], '');
      expect(emptyPayload['positionMs'], 50);
    });

    test('payload fallbackSubtitle follows MusicTrack.subtitle rules', () {
      Map<String, dynamic> subtitleFor(String artist, String album) =>
          buildDesktopLyricsPayload(
            document: null,
            track: _track(artist: artist, album: album),
            position: Duration.zero,
            playing: false,
            style: const MusicDesktopLyricsStyle(),
          );
      expect(subtitleFor('歌手', '')['fallbackSubtitle'], '歌手');
      expect(subtitleFor('', '专辑')['fallbackSubtitle'], '专辑');
      expect(subtitleFor(' ', '  ')['fallbackSubtitle'], '');
      expect(subtitleFor('歌手', '专辑')['fallbackSubtitle'], '歌手 · 专辑');
    });

    test('desktopLyricsColorArgb maps auto and palette colors', () {
      expect(desktopLyricsColorArgb(MusicLyricColor.auto), 0x8FFFFFFF);
      expect(
        desktopLyricsColorArgb(MusicLyricColor.auto, highlight: true),
        0xFFFFFFFF,
      );
      const palette = <MusicLyricColor, int>{
        MusicLyricColor.white: 0xFFFFFFFF,
        MusicLyricColor.pink: 0xFFFF8FB1,
        MusicLyricColor.red: 0xFFFF6B6B,
        MusicLyricColor.orange: 0xFFFFB067,
        MusicLyricColor.yellow: 0xFFFFE36E,
        MusicLyricColor.green: 0xFF7DE2A0,
        MusicLyricColor.cyan: 0xFF62E0E6,
        MusicLyricColor.blue: 0xFF7FB5FF,
        MusicLyricColor.purple: 0xFFB99CFF,
      };
      for (final entry in palette.entries) {
        expect(
          desktopLyricsColorArgb(entry.key),
          entry.value,
          reason: entry.key.name,
        );
        expect(
          desktopLyricsColorArgb(entry.key, highlight: true),
          entry.value,
          reason: '${entry.key.name} highlight',
        );
      }
    });

    test('fullscreen font size mapping and update builder', () {
      expect(desktopLyricsFontSizeSp(MusicLyricFontSize.small), 17.0);
      expect(desktopLyricsFontSizeSp(MusicLyricFontSize.medium), 20.0);
      expect(desktopLyricsFontSizeSp(MusicLyricFontSize.large), 24.0);
      expect(
        buildDesktopLyricsUpdate(
          position: const Duration(milliseconds: 2500),
          playing: true,
        ),
        <String, dynamic>{'positionMs': 2500, 'playing': true},
      );
    });

    test('desktop style builder maps independent desktop style fields', () {
      expect(
        buildDesktopLyricsStyle(const MusicDesktopLyricsStyle()),
        <String, dynamic>{
          'baseColor': 0x8FFFFFFF,
          'highlightColor': 0xFFFFFFFF,
          'highlightEndColor': 0xFFFFFFFF,
          'fontSize': 20.0,
          'karaokeGradient': true,
          'lineCount': 2,
          'position': 'top',
          'statusBarWidthFraction': 0.6,
          'statusBarHorizontalOffset': 0.0,
          'statusBarVerticalOffset': 0.0,
        },
      );
      expect(
        buildDesktopLyricsStyle(
          const MusicDesktopLyricsStyle(
            fontSize: 28,
            baseColor: MusicLyricColor.pink,
            highlightColor: MusicLyricColor.cyan,
            gradientEndColor: MusicLyricColor.yellow,
            karaokeGradient: false,
            lineCount: 3,
            position: MusicDesktopLyricsPosition.bottom,
            statusBarWidthFraction: 0.75,
            statusBarHorizontalOffset: 24.0,
            statusBarVerticalOffset: -6.0,
          ),
        ),
        <String, dynamic>{
          'baseColor': 0xFFFF8FB1,
          'highlightColor': 0xFF62E0E6,
          'highlightEndColor': 0xFFFFE36E,
          'fontSize': 28.0,
          'karaokeGradient': false,
          'lineCount': 3,
          'position': 'bottom',
          'statusBarWidthFraction': 0.75,
          'statusBarHorizontalOffset': 24.0,
          'statusBarVerticalOffset': -6.0,
        },
      );
      // gradientEndColor auto 跟随 highlightColor。
      final autoEnd = buildDesktopLyricsStyle(
        const MusicDesktopLyricsStyle(highlightColor: MusicLyricColor.green),
      );
      expect(autoEnd['highlightColor'], 0xFF7DE2A0);
      expect(autoEnd['highlightEndColor'], 0xFF7DE2A0);
      // 高亮色与结束色各自 auto 时均为不透明白。
      final bothAuto = buildDesktopLyricsStyle(const MusicDesktopLyricsStyle());
      expect(bothAuto['highlightColor'], 0xFFFFFFFF);
      expect(bothAuto['highlightEndColor'], 0xFFFFFFFF);
      // 规范化：字号夹紧取整、非有限回退 20、非法行数回退 2。
      final normalized = buildDesktopLyricsStyle(
        const MusicDesktopLyricsStyle(
          fontSize: 99,
          lineCount: 7,
          position: MusicDesktopLyricsPosition.center,
        ),
      );
      expect(normalized['fontSize'], 40.0);
      expect(normalized['lineCount'], 2);
      expect(normalized['position'], 'center');
      expect(
        buildDesktopLyricsStyle(
          const MusicDesktopLyricsStyle(fontSize: double.nan),
        )['fontSize'],
        20.0,
      );
      expect(
        buildDesktopLyricsStyle(
          const MusicDesktopLyricsStyle(fontSize: 17.6),
        )['fontSize'],
        18.0,
      );
      // 状态栏布局字段：宽度比例保留 2 位小数；偏移 clamp 后取整数 dp；
      // 非有限值回退默认。
      final statusBarNormalized = buildDesktopLyricsStyle(
        const MusicDesktopLyricsStyle(
          statusBarWidthFraction: 0.573,
          statusBarHorizontalOffset: 20.6,
          statusBarVerticalOffset: -3.4,
        ),
      );
      expect(statusBarNormalized['statusBarWidthFraction'], 0.57);
      expect(statusBarNormalized['statusBarHorizontalOffset'], 21.0);
      expect(statusBarNormalized['statusBarVerticalOffset'], -3.0);
      final statusBarClamped = buildDesktopLyricsStyle(
        const MusicDesktopLyricsStyle(
          statusBarWidthFraction: 9.0,
          statusBarHorizontalOffset: 999.0,
          statusBarVerticalOffset: -999.0,
        ),
      );
      expect(statusBarClamped['statusBarWidthFraction'], 1.0);
      expect(statusBarClamped['statusBarHorizontalOffset'], 120.0);
      expect(statusBarClamped['statusBarVerticalOffset'], -12.0);
      final statusBarFloored = buildDesktopLyricsStyle(
        const MusicDesktopLyricsStyle(
          statusBarWidthFraction: 0.1,
          statusBarHorizontalOffset: -999.0,
          statusBarVerticalOffset: 999.0,
        ),
      );
      expect(statusBarFloored['statusBarWidthFraction'], 0.3);
      expect(statusBarFloored['statusBarHorizontalOffset'], -120.0);
      expect(statusBarFloored['statusBarVerticalOffset'], 12.0);
      final statusBarNonFinite = buildDesktopLyricsStyle(
        const MusicDesktopLyricsStyle(
          statusBarWidthFraction: double.nan,
          statusBarHorizontalOffset: double.infinity,
          statusBarVerticalOffset: double.negativeInfinity,
        ),
      );
      expect(statusBarNonFinite['statusBarWidthFraction'], 0.6);
      expect(statusBarNonFinite['statusBarHorizontalOffset'], 0.0);
      expect(statusBarNonFinite['statusBarVerticalOffset'], 0.0);
    });

    test('payload carries mode defaulting to panel, capsule or statusBar', () {
      final track = _track(title: '模式');
      final panel = buildDesktopLyricsPayload(
        document: null,
        track: track,
        position: Duration.zero,
        playing: false,
        style: const MusicDesktopLyricsStyle(),
      );
      expect(panel['mode'], 'panel');
      final capsule = buildDesktopLyricsPayload(
        document: null,
        track: track,
        position: const Duration(milliseconds: 100),
        playing: true,
        style: const MusicDesktopLyricsStyle(),
        mode: MusicDesktopLyricsMode.capsule,
      );
      expect(capsule['mode'], 'capsule');
      expect(capsule['fallbackTitle'], '模式');
      expect(capsule['lines'], isEmpty);
      final statusBar = buildDesktopLyricsPayload(
        document: null,
        track: track,
        position: const Duration(milliseconds: 120),
        playing: true,
        style: const MusicDesktopLyricsStyle(
          statusBarWidthFraction: 0.75,
          statusBarHorizontalOffset: -12.0,
          statusBarVerticalOffset: 3.0,
        ),
        mode: MusicDesktopLyricsMode.statusBar,
      );
      expect(statusBar['mode'], 'statusBar');
      expect(statusBar['fallbackTitle'], '模式');
      expect(statusBar['positionMs'], 120);
      expect(statusBar['playing'], isTrue);
      expect(statusBar['lines'], isEmpty);
      final statusBarStyle = statusBar['style'] as Map<String, dynamic>;
      expect(statusBarStyle['statusBarWidthFraction'], 0.75);
      expect(statusBarStyle['statusBarHorizontalOffset'], -12.0);
      expect(statusBarStyle['statusBarVerticalOffset'], 3.0);
    });

    test(
      'musicDesktopLyricsModeFromName maps statusBar and capsule, falling back to panel',
      () {
        expect(
          musicDesktopLyricsModeFromName('statusBar'),
          MusicDesktopLyricsMode.statusBar,
        );
        expect(
          musicDesktopLyricsModeFromName('statusbar'),
          MusicDesktopLyricsMode.statusBar,
        );
        expect(
          musicDesktopLyricsModeFromName('capsule'),
          MusicDesktopLyricsMode.capsule,
        );
        expect(
          musicDesktopLyricsModeFromName('panel'),
          MusicDesktopLyricsMode.panel,
        );
        expect(
          musicDesktopLyricsModeFromName(null),
          MusicDesktopLyricsMode.panel,
        );
        for (final raw in <Object?>[
          'STATUS_BAR',
          'STATUSBAR',
          'StatusBar',
          'Statusbar',
          ' statusbar ',
          'statusBar ',
          'STATUS_BAR',
          'CAPSULE',
          ' capsule ',
          'panels',
          '',
          42,
          true,
          <String, dynamic>{},
          <Object?>[],
        ]) {
          expect(
            musicDesktopLyricsModeFromName(raw),
            MusicDesktopLyricsMode.panel,
            reason: '$raw',
          );
        }
      },
    );
  });

  group('attach', () {
    test(
      'attach is idempotent and only queries support when persisted disabled',
      () async {
        final h = _harness();
        final first = h.controller.attach();
        final second = h.controller.attach();
        expect(identical(first, second), isTrue);
        await first;
        await h.controller.attach();
        expect(h.channel.methods, <String>['isSupported']);
        expect(h.events.listenCount, 1);
        expect(h.library.savedDesktopLyrics, isEmpty);
        expect(h.controller.enabled.value, isFalse);
      },
    );

    test(
      'attach restores saved enabled state when supported and permitted',
      () async {
        final h = _harness(desktopLyrics: <String, dynamic>{'enabled': true});
        final track = _track(id: 't1', title: '恢复');
        h.player.setCurrent(track);
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(1000, '第一句')],
        );
        await h.controller.attach();
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.countOf('isSupported'), 1);
        expect(h.channel.countOf('hasPermission'), 1);
        expect(h.channel.countOf('show'), 1);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['mode'], 'panel');
        final line = (payload['lines'] as List<dynamic>).single;
        expect(line['text'], '第一句');
        expect(payload['fallbackTitle'], '恢复');
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
        ]);
      },
    );

    test(
      'attach restores enabled with no current track and waits for playback',
      () async {
        final h = _harness(desktopLyrics: <String, dynamic>{'enabled': true});
        await h.controller.attach();
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.countOf('show'), 0);
        h.player.setCurrent(_track(title: '待播'));
        await _flush();
        expect(h.channel.countOf('show'), 1);
        expect(h.channel.payloadsFor('show').single['fallbackTitle'], '待播');
      },
    );

    test(
      'attach clears saved enabled state when permission is missing',
      () async {
        final h = _harness(desktopLyrics: <String, dynamic>{'enabled': true});
        h.channel.hasPermission = false;
        await h.controller.attach();
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.countOf('show'), 0);
        expect(h.channel.countOf('requestPermission'), 0);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
      },
    );

    test(
      'attach clears saved enabled state when native is unsupported',
      () async {
        final h = _harness(desktopLyrics: <String, dynamic>{'enabled': true});
        h.channel.supportedResult = false;
        await h.controller.attach();
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.countOf('hasPermission'), 0);
        expect(h.channel.countOf('show'), 0);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
      },
    );

    test('attach swallows missing plugin channel and event errors', () async {
      final h = _harness(desktopLyrics: <String, dynamic>{'enabled': true});
      h.channel.supportedError = MissingPluginException('no plugin');
      h.channel.hasPermissionError = MissingPluginException('no plugin');
      h.events.listenError = MissingPluginException('no events');
      await h.controller.attach();
      expect(h.controller.enabled.value, isFalse);
      expect(h.channel.countOf('show'), 0);
      expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
        <String, dynamic>{'enabled': false, 'mode': 'panel'},
      ]);
      expect(
        await h.controller.toggle(),
        MusicDesktopLyricsOutcome.unsupported,
      );
      expect(
        await h.controller.enableAfterPermission(),
        MusicDesktopLyricsOutcome.unsupported,
      );
    });

    test(
      'attach still restores when subscribing to native events throws',
      () async {
        final h = _harness(desktopLyrics: <String, dynamic>{'enabled': true});
        h.events.listenError = StateError('events unavailable');
        h.player.setCurrent(_track());
        await h.controller.attach();
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.countOf('show'), 1);
      },
    );

    test('attach tolerates corrupt or unreadable persisted config', () async {
      final h1 = _harness(desktopLyrics: <String, dynamic>{'enabled': 'yes'});
      await h1.controller.attach();
      expect(h1.controller.enabled.value, isFalse);
      expect(h1.controller.mode.value, MusicDesktopLyricsMode.panel);
      expect(h1.channel.countOf('show'), 0);
      expect(h1.library.savedDesktopLyrics, isEmpty);

      final h2 = _harness(desktopLyrics: <String, dynamic>{'enabled': true});
      h2.library.readError = StateError('read failed');
      await h2.controller.attach();
      expect(h2.controller.enabled.value, isFalse);
      expect(h2.controller.mode.value, MusicDesktopLyricsMode.panel);
      expect(h2.channel.countOf('hasPermission'), 0);
      expect(h2.library.savedDesktopLyrics, isEmpty);
    });

    test(
      'attach restores saved capsule mode without enabling when disabled',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{'enabled': false, 'mode': 'capsule'},
        );
        await h.controller.attach();
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.countOf('show'), 0);
        expect(h.channel.countOf('hasPermission'), 0);
        expect(h.library.savedDesktopLyrics, isEmpty);
      },
    );

    test('attach treats legacy config without mode as panel', () async {
      final h = _harness(desktopLyrics: <String, dynamic>{'enabled': false});
      await h.controller.attach();
      expect(h.controller.mode.value, MusicDesktopLyricsMode.panel);
      expect(h.controller.enabled.value, isFalse);
      expect(h.library.savedDesktopLyrics, isEmpty);
    });

    test('attach ignores unknown saved mode and falls back to panel', () async {
      final h = _harness(
        desktopLyrics: <String, dynamic>{'enabled': false, 'mode': 'nearby'},
      );
      await h.controller.attach();
      expect(h.controller.mode.value, MusicDesktopLyricsMode.panel);
      expect(h.library.savedDesktopLyrics, isEmpty);
    });

    test(
      'attach restores enabled capsule mode and shows with mode capsule',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'capsule'},
        );
        h.player.setCurrent(_track(id: 't1', title: '胶囊恢复'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(1000, '第一句')],
        );
        await h.controller.attach();
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.controller.enabled.value, isTrue);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['mode'], 'capsule');
        expect((payload['lines'] as List<dynamic>).single['text'], '第一句');
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'capsule'},
        ]);
      },
    );

    test(
      'attach cleanup for missing permission or unsupported keeps capsule mode',
      () async {
        final noPermission = _harness(
          desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'capsule'},
        );
        noPermission.channel.hasPermission = false;
        await noPermission.controller.attach();
        expect(
          noPermission.controller.mode.value,
          MusicDesktopLyricsMode.capsule,
        );
        expect(noPermission.controller.enabled.value, isFalse);
        expect(noPermission.channel.countOf('show'), 0);
        expect(noPermission.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'capsule'},
        ]);

        final unsupported = _harness(
          desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'capsule'},
        );
        unsupported.channel.supportedResult = false;
        await unsupported.controller.attach();
        expect(
          unsupported.controller.mode.value,
          MusicDesktopLyricsMode.capsule,
        );
        expect(unsupported.controller.enabled.value, isFalse);
        expect(unsupported.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'capsule'},
        ]);
      },
    );
  });

  group('toggle and permission flow', () {
    test('toggle returns unsupported when plugin is not supported', () async {
      final h = _harness();
      h.channel.supportedResult = false;
      await h.controller.attach();
      expect(
        await h.controller.toggle(),
        MusicDesktopLyricsOutcome.unsupported,
      );
      expect(h.channel.countOf('hasPermission'), 0);
      expect(h.channel.countOf('show'), 0);
      expect(h.library.savedDesktopLyrics, isEmpty);
    });

    test('toggle works before attach by querying support lazily', () async {
      final h = _harness();
      h.channel.hasPermission = false;
      expect(
        await h.controller.toggle(),
        MusicDesktopLyricsOutcome.permissionRequired,
      );
      expect(h.channel.countOf('isSupported'), 1);
      expect(h.channel.countOf('hasPermission'), 1);
      expect(h.channel.countOf('requestPermission'), 1);
      expect(h.controller.enabled.value, isFalse);
    });

    test(
      'toggle requests overlay permission and reports permissionRequired when launched',
      () async {
        final h = _harness();
        h.channel.hasPermission = false;
        await h.controller.attach();
        h.player.setCurrent(_track());
        expect(
          await h.controller.toggle(),
          MusicDesktopLyricsOutcome.permissionRequired,
        );
        expect(h.channel.countOf('requestPermission'), 1);
        expect(h.channel.countOf('show'), 0);
        expect(h.controller.enabled.value, isFalse);
        expect(h.library.savedDesktopLyrics, isEmpty);
      },
    );

    test(
      'toggle reports failed when permission request is refused or throws',
      () async {
        final h = _harness();
        h.channel.hasPermission = false;
        h.channel.requestPermissionResult = false;
        await h.controller.attach();
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.failed);
        expect(h.channel.countOf('requestPermission'), 1);

        h.channel.requestPermissionError = PlatformException(code: 'DENIED');
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.failed);
        expect(h.channel.countOf('requestPermission'), 2);
        expect(h.controller.enabled.value, isFalse);
        expect(h.library.savedDesktopLyrics, isEmpty);
      },
    );

    test(
      'toggle enables overlay, sends payload and persists enabled state',
      () async {
        final h = _harness();
        await h.controller.attach();
        final track = _track(
          id: 't1',
          title: '晴天',
          artist: '周杰伦',
          album: '',
          durationMs: 15000,
        );
        h.player.setCurrent(
          track,
          position: const Duration(milliseconds: 2000),
        );
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[
            _line(
              1000,
              '故事的小黄花',
              words: <LrcWord>[_word(1000, '故事'), _word(1300, '的小黄花')],
              wordEndMs: 2500,
            ),
          ],
        );
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.controller.enabled.value, isTrue);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
        ]);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['positionMs'], 2000);
        expect(payload['playing'], isFalse);
        expect(payload['fallbackTitle'], '晴天');
        expect(payload['fallbackSubtitle'], '周杰伦');
        final line = (payload['lines'] as List<dynamic>).single;
        expect(line['timeMs'], 1000);
        expect(line['endMs'], 15000);
        expect(line['text'], '故事的小黄花');
        final words = line['words'] as List<dynamic>;
        expect(words.length, 2);
        expect(words[0], <String, dynamic>{
          'startMs': 1000,
          'endMs': 1300,
          'text': '故事',
        });
        expect(words[1], <String, dynamic>{
          'startMs': 1300,
          'endMs': 2500,
          'text': '的小黄花',
        });
      },
    );

    test(
      'toggle disables enabled overlay, hides natively and persists false',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.disabled);
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.countOf('hide'), 1);
        expect(h.channel.countOf('show'), 0);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.countOf('show'), 1);
      },
    );

    test(
      'disable persists false and hides even when enabled without a track',
      () async {
        final h = _harness();
        await h.controller.attach();
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.countOf('show'), 0);
        await h.controller.disable();
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.countOf('hide'), 1);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
      },
    );

    test(
      'toggle rolls back enabled state and persistence when show returns false',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        h.channel.showResult = false;
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.failed);
        expect(h.controller.enabled.value, isFalse);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
        expect(h.channel.countOf('hide'), 0);
      },
    );

    test(
      'toggle rolls back when show throws platform or missing plugin errors',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        h.channel.showError = PlatformException(
          code: 'OVERLAY_FAILED',
          message: 'denied',
        );
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.failed);
        expect(h.controller.enabled.value, isFalse);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
        h.channel.showError = MissingPluginException('gone');
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.failed);
        expect(h.controller.enabled.value, isFalse);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
      },
    );

    test('persistence failures do not block enabling or disabling', () async {
      final h = _harness();
      await h.controller.attach();
      h.player.setCurrent(_track());
      h.library.saveError = StateError('disk full');
      expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
      expect(h.controller.enabled.value, isTrue);
      await h.controller.disable();
      expect(h.controller.enabled.value, isFalse);
      expect(h.library.savedDesktopLyrics, isEmpty);
      expect(h.channel.countOf('hide'), 1);
    });

    test(
      'enableAfterPermission reports permissionDenied when permission is still missing',
      () async {
        final h = _harness();
        h.channel.hasPermission = false;
        await h.controller.attach();
        h.player.setCurrent(_track());
        expect(
          await h.controller.enableAfterPermission(),
          MusicDesktopLyricsOutcome.permissionDenied,
        );
        expect(h.channel.countOf('show'), 0);
        expect(h.controller.enabled.value, isFalse);
        expect(h.library.savedDesktopLyrics, isEmpty);
      },
    );

    test(
      'enableAfterPermission returns unsupported when native is unsupported',
      () async {
        final h = _harness();
        h.channel.supportedResult = false;
        await h.controller.attach();
        expect(
          await h.controller.enableAfterPermission(),
          MusicDesktopLyricsOutcome.unsupported,
        );
      },
    );

    test(
      'enableAfterPermission enables and shows once permission is granted',
      () async {
        final h = _harness();
        h.channel.hasPermission = false;
        await h.controller.attach();
        h.player.setCurrent(_track(title: '授权'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(500, '开始')],
        );
        expect(
          await h.controller.toggle(),
          MusicDesktopLyricsOutcome.permissionRequired,
        );
        h.channel.hasPermission = true;
        expect(
          await h.controller.enableAfterPermission(),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.controller.enabled.value, isTrue);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
        ]);
        final payload = h.channel.payloadsFor('show').single;
        expect((payload['lines'] as List<dynamic>).single['text'], '开始');
      },
    );

    test(
      'enabling without a current track shows once playback starts',
      () async {
        final h = _harness();
        await h.controller.attach();
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.countOf('show'), 0);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
        ]);

        final track = _track(title: '稍后');
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(200, '来了')],
        );
        h.player.setCurrent(track, position: const Duration(milliseconds: 300));
        await _flush();
        expect(h.channel.countOf('show'), 1);
        final payload = h.channel.payloadsFor('show').single;
        expect((payload['lines'] as List<dynamic>).single['text'], '来了');
        expect(payload['fallbackTitle'], '稍后');
        expect(payload['positionMs'], 300);
        expect(h.lyricsStore.loadedTrackIds, <String>['t1']);
      },
    );

    test(
      'activation follows a track switch while lyrics are loading',
      () async {
        final h = _harness();
        await h.controller.attach();
        final gateA = Completer<void>();
        h.lyricsStore.loadGates['a'] = gateA;
        h.lyricsStore.documents['a'] = LrcDocument(
          lines: <LrcLine>[_line(100, '旧歌')],
        );
        h.lyricsStore.documents['b'] = LrcDocument(
          lines: <LrcLine>[_line(200, '新歌')],
        );
        h.player.setCurrent(_track(id: 'a', title: 'A'));
        final enabling = h.controller.toggle();
        await _flush();
        expect(h.lyricsStore.loadedTrackIds, <String>['a']);
        h.player.setCurrent(_track(id: 'b', title: 'B'));
        gateA.complete();
        expect(await enabling, MusicDesktopLyricsOutcome.enabled);
        expect(h.controller.enabled.value, isTrue);
        expect(h.lyricsStore.loadedTrackIds, <String>['a', 'b']);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['fallbackTitle'], 'B');
        expect((payload['lines'] as List<dynamic>).single['text'], '新歌');
      },
    );

    test(
      'disable queued during lyrics load runs after activation and hides',
      () async {
        final h = _harness();
        await h.controller.attach();
        final gate = Completer<void>();
        h.lyricsStore.loadGates['t1'] = gate;
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '迟到')],
        );
        h.player.setCurrent(_track());
        final enabling = h.controller.toggle();
        await _flush();
        final disabling = h.controller.disable();
        await _flush();
        gate.complete();
        expect(await enabling, MusicDesktopLyricsOutcome.enabled);
        await disabling;
        await _flush();
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.countOf('show'), 1);
        expect(h.channel.countOf('hide'), 1);
        expect(h.channel.methods.last, 'hide');
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
      },
    );

    test(
      'toggle uses the current capsule mode for show, disable and persistence',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track(title: '胶囊开关'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.disabled,
        );
        expect(h.channel.countOf('show'), 0);
        expect(h.channel.countOf('requestPermission'), 0);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'capsule'},
        ]);
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.payloadsFor('show').single['mode'], 'capsule');
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'capsule',
        });
        h.channel.calls.clear();
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.disabled);
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.countOf('hide'), 1);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': false,
          'mode': 'capsule',
        });
      },
    );

    test(
      'enableAfterPermission continues with capsule mode chosen before permission',
      () async {
        final h = _harness();
        h.channel.hasPermission = false;
        await h.controller.attach();
        h.player.setCurrent(_track(title: '权限胶囊'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(500, '开始')],
        );
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.disabled,
        );
        expect(
          await h.controller.toggle(),
          MusicDesktopLyricsOutcome.permissionRequired,
        );
        expect(h.channel.countOf('requestPermission'), 1);
        expect(h.channel.countOf('show'), 0);
        expect(h.controller.enabled.value, isFalse);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        h.channel.hasPermission = true;
        expect(
          await h.controller.enableAfterPermission(),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.controller.enabled.value, isTrue);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['mode'], 'capsule');
        expect((payload['lines'] as List<dynamic>).single['text'], '开始');
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'capsule',
        });
      },
    );
  });

  group('display mode', () {
    test(
      'setDisplayMode while disabled only persists without permission or show',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.channel.calls.clear();
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.disabled,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.calls, isEmpty);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'capsule'},
        ]);
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.panel),
          MusicDesktopLyricsOutcome.disabled,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.panel);
        expect(h.channel.calls, isEmpty);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'capsule'},
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
      },
    );

    test(
      'setDisplayMode panel to capsule while enabled hides then shows capsule',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track(title: '切换'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '第一句'), _line(2000, '第二句')],
        );
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.channel.payloadsFor('show').single['mode'], 'panel');
        h.channel.calls.clear();
        final noticed = <MusicDesktopLyricsMode>[];
        h.controller.mode.addListener(() {
          noticed.add(h.controller.mode.value);
        });
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(noticed, <MusicDesktopLyricsMode>[
          MusicDesktopLyricsMode.capsule,
        ]);
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.methods, <String>['hide', 'show']);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['mode'], 'capsule');
        expect(payload['fallbackTitle'], '切换');
        expect((payload['lines'] as List<dynamic>).length, 2);
        expect(h.lyricsStore.loadedTrackIds, <String>['t1', 't1']);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'capsule',
        });
      },
    );

    test(
      'setDisplayMode capsule to panel while enabled hides then shows panel',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'capsule'},
        );
        h.player.setCurrent(_track(title: '反向'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '第一句'), _line(2000, '第二句')],
        );
        await h.controller.attach();
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.channel.payloadsFor('show').single['mode'], 'capsule');
        h.channel.calls.clear();
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.panel),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.panel);
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.methods, <String>['hide', 'show']);
        expect(h.channel.payloadsFor('show').single['mode'], 'panel');
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'panel',
        });
      },
    );

    test('setDisplayMode with the same mode is a persisted no-op', () async {
      final h = _harness();
      await h.controller.attach();
      h.player.setCurrent(_track());
      h.lyricsStore.documents['t1'] = LrcDocument(
        lines: <LrcLine>[_line(100, '行')],
      );
      expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
      h.channel.calls.clear();
      expect(
        await h.controller.setDisplayMode(MusicDesktopLyricsMode.panel),
        MusicDesktopLyricsOutcome.enabled,
      );
      expect(h.channel.calls, isEmpty);
      expect(h.controller.mode.value, MusicDesktopLyricsMode.panel);
      expect(h.controller.enabled.value, isTrue);
      expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
        'enabled': true,
        'mode': 'panel',
      });

      final disabled = _harness(
        desktopLyrics: <String, dynamic>{'enabled': false, 'mode': 'capsule'},
      );
      await disabled.controller.attach();
      disabled.channel.calls.clear();
      expect(
        await disabled.controller.setDisplayMode(
          MusicDesktopLyricsMode.capsule,
        ),
        MusicDesktopLyricsOutcome.disabled,
      );
      expect(disabled.channel.calls, isEmpty);
      expect(disabled.controller.mode.value, MusicDesktopLyricsMode.capsule);
      expect(disabled.controller.enabled.value, isFalse);
      expect(disabled.library.savedDesktopLyrics.last, <String, dynamic>{
        'enabled': false,
        'mode': 'capsule',
      });
    });

    test(
      'mode switch show failure disables and keeps the newly selected mode',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();
        h.channel.showResult = false;
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.failed,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.methods, <String>['hide', 'show']);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': false,
          'mode': 'capsule',
        });

        h.channel.calls.clear();
        h.channel.showResult = true;
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.channel.payloadsFor('show').single['mode'], 'capsule');
        h.channel.calls.clear();
        h.channel.showError = PlatformException(code: 'OVERLAY_FAILED');
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.panel),
          MusicDesktopLyricsOutcome.failed,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.panel);
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.methods, <String>['hide', 'show']);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': false,
          'mode': 'panel',
        });
      },
    );

    test('native closed keeps the selected capsule mode', () async {
      final h = _harness(
        desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'capsule'},
      );
      h.player.setCurrent(_track(title: '关闭保留'));
      h.lyricsStore.documents['t1'] = LrcDocument(
        lines: <LrcLine>[_line(100, '行')],
      );
      await h.controller.attach();
      h.channel.calls.clear();
      h.events.add(<String, dynamic>{'type': 'closed'});
      await _flush();
      expect(h.controller.enabled.value, isFalse);
      expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
      expect(h.channel.countOf('hide'), 1);
      expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
        'enabled': false,
        'mode': 'capsule',
      });
      expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
      expect(h.channel.payloadsFor('show').single['mode'], 'capsule');
    });

    test(
      'desktop style changes in capsule mode re-show with mode capsule',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'capsule'},
        );
        h.player.setCurrent(_track(title: '胶囊样式'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        await h.controller.attach();
        h.channel.calls.clear();
        h.appearance.desktopLyricsStyle.value = const MusicDesktopLyricsStyle(
          fontSize: 28,
          baseColor: MusicLyricColor.pink,
          highlightColor: MusicLyricColor.cyan,
          gradientEndColor: MusicLyricColor.yellow,
          karaokeGradient: false,
          lineCount: 3,
          position: MusicDesktopLyricsPosition.bottom,
        );
        await _flush();
        expect(h.channel.countOf('show'), 1);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['mode'], 'capsule');
        expect(payload['style'], <String, dynamic>{
          'baseColor': 0xFFFF8FB1,
          'highlightColor': 0xFF62E0E6,
          'highlightEndColor': 0xFFFFE36E,
          'fontSize': 28.0,
          'karaokeGradient': false,
          'lineCount': 3,
          'position': 'bottom',
          'statusBarWidthFraction': 0.6,
          'statusBarHorizontalOffset': 0.0,
          'statusBarVerticalOffset': 0.0,
        });
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'capsule',
        });
      },
    );

    test(
      'dispose releases the mode notifier and blocks setDisplayMode',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{'enabled': false, 'mode': 'capsule'},
        );
        await h.controller.attach();
        final mode = h.controller.mode;
        expect(mode.value, MusicDesktopLyricsMode.capsule);
        h.controller.dispose();
        expect(mode.value, MusicDesktopLyricsMode.capsule);
        expect(() => mode.addListener(() {}), throwsStateError);
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.panel),
          MusicDesktopLyricsOutcome.failed,
        );
        h.controller.dispose();
      },
    );

    test(
      'setDisplayMode without prior attach restores saved enabled and switches',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'panel'},
        );
        h.player.setCurrent(_track(title: '自动恢复'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.channel.countOf('isSupported'), 1);
        expect(h.channel.countOf('hasPermission'), 1);
        expect(h.controller.enabled.value, isTrue);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        final payloads = h.channel.payloadsFor('show');
        expect(payloads.map((payload) => payload['mode']).toList(), <String>[
          'panel',
          'capsule',
        ]);
        expect(
          h.channel.methods,
          containsAllInOrder(<String>[
            'isSupported',
            'hasPermission',
            'show',
            'hide',
            'show',
          ]),
        );
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
          <String, dynamic>{'enabled': true, 'mode': 'capsule'},
        ]);
      },
    );

    test(
      'setDisplayMode without prior attach keeps stored disabled state',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{'enabled': false, 'mode': 'panel'},
        );
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.disabled,
        );
        expect(h.channel.countOf('isSupported'), 1);
        expect(h.channel.countOf('hasPermission'), 0);
        expect(h.channel.countOf('show'), 0);
        expect(h.controller.enabled.value, isFalse);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'capsule'},
        ]);
      },
    );

    test(
      'setDisplayMode while enabled without a track keeps enabled and shows new mode later',
      () async {
        final h = _harness();
        await h.controller.attach();
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.countOf('show'), 0);
        h.channel.calls.clear();
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.countOf('show'), 0);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'capsule',
        });
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        h.player.setCurrent(_track(title: '稍后胶囊'));
        await _flush();
        expect(h.channel.countOf('show'), 1);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['mode'], 'capsule');
        expect(payload['fallbackTitle'], '稍后胶囊');
        expect(h.controller.enabled.value, isTrue);
      },
    );

    test(
      'mode switch with unchanged style still shows; normalized-equal style change is skipped',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track(title: '样式不变'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();
        // 模式切换即使样式未变也必须 hide→show 新模式（不被 _shownStyle 比较跳过）。
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.channel.methods, <String>['hide', 'show']);
        expect(h.channel.payloadsFor('show').single['mode'], 'capsule');
        h.channel.calls.clear();
        // 切换成功后 _shownStyle 已是胶囊载荷样式：规范化后相同的样式变化仍跳过。
        h.appearance.desktopLyricsStyle.value = const MusicDesktopLyricsStyle(
          fontSize: 20.4,
        );
        await _flush();
        expect(h.channel.countOf('show'), 0);
        // 样式实际变化才重发 show，并继续携带 mode=capsule。
        h.appearance.desktopLyricsStyle.value = const MusicDesktopLyricsStyle(
          fontSize: 20.4,
          baseColor: MusicLyricColor.pink,
        );
        await _flush();
        expect(h.channel.countOf('show'), 1);
        expect(h.channel.payloadsFor('show').single['mode'], 'capsule');
      },
    );
  });

  group('statusBar display mode', () {
    test('attach restores enabled statusBar mode and shows payload', () async {
      final h = _harness(
        desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'statusBar'},
      );
      h.player.setCurrent(_track(title: '状态栏恢复'));
      h.lyricsStore.documents['t1'] = LrcDocument(
        lines: <LrcLine>[_line(1000, '第一句')],
      );
      await h.controller.attach();
      expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
      expect(h.controller.enabled.value, isTrue);
      final payload = h.channel.payloadsFor('show').single;
      expect(payload['mode'], 'statusBar');
      expect(payload['fallbackTitle'], '状态栏恢复');
      expect((payload['lines'] as List<dynamic>).single['text'], '第一句');
      final style = payload['style'] as Map<String, dynamic>;
      expect(style['statusBarWidthFraction'], 0.6);
      expect(style['statusBarHorizontalOffset'], 0.0);
      expect(style['statusBarVerticalOffset'], 0.0);
      expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
        <String, dynamic>{'enabled': true, 'mode': 'statusBar'},
      ]);
    });

    test(
      'attach restores lowercase statusbar preference while disabled',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{
            'enabled': false,
            'mode': 'statusbar',
          },
        );
        await h.controller.attach();
        expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.countOf('show'), 0);
        expect(h.channel.countOf('hasPermission'), 0);
        expect(h.library.savedDesktopLyrics, isEmpty);
      },
    );

    test('attach keeps statusBar mode when cleanup clears enabled', () async {
      final noPermission = _harness(
        desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'statusBar'},
      );
      noPermission.channel.hasPermission = false;
      await noPermission.controller.attach();
      expect(
        noPermission.controller.mode.value,
        MusicDesktopLyricsMode.statusBar,
      );
      expect(noPermission.controller.enabled.value, isFalse);
      expect(noPermission.channel.countOf('show'), 0);
      expect(noPermission.library.savedDesktopLyrics, <Map<String, dynamic>>[
        <String, dynamic>{'enabled': false, 'mode': 'statusBar'},
      ]);

      final unsupported = _harness(
        desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'statusBar'},
      );
      unsupported.channel.supportedResult = false;
      await unsupported.controller.attach();
      expect(
        unsupported.controller.mode.value,
        MusicDesktopLyricsMode.statusBar,
      );
      expect(unsupported.controller.enabled.value, isFalse);
      expect(unsupported.library.savedDesktopLyrics, <Map<String, dynamic>>[
        <String, dynamic>{'enabled': false, 'mode': 'statusBar'},
      ]);
    });

    test(
      'setDisplayMode(statusBar) while disabled only persists preference',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.channel.calls.clear();
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.statusBar),
          MusicDesktopLyricsOutcome.disabled,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.calls, isEmpty);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': false, 'mode': 'statusBar'},
        ]);
        // 同模式：仍只持久化偏好，不重发 show/hide。
        h.channel.calls.clear();
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.statusBar),
          MusicDesktopLyricsOutcome.disabled,
        );
        expect(h.channel.calls, isEmpty);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': false,
          'mode': 'statusBar',
        });
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.panel),
          MusicDesktopLyricsOutcome.disabled,
        );
        expect(h.channel.calls, isEmpty);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': false,
          'mode': 'panel',
        });
      },
    );

    test(
      'enabled panel/capsule/statusBar switches hide then show new mode',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track(title: '切换状态栏'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '第一句'), _line(2000, '第二句')],
        );
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.channel.payloadsFor('show').single['mode'], 'panel');

        h.channel.calls.clear();
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.statusBar),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.methods, <String>['hide', 'show']);
        var payload = h.channel.payloadsFor('show').single;
        expect(payload['mode'], 'statusBar');
        expect(payload['fallbackTitle'], '切换状态栏');
        expect((payload['lines'] as List<dynamic>).length, 2);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'statusBar',
        });

        h.channel.calls.clear();
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.channel.methods, <String>['hide', 'show']);
        expect(h.channel.payloadsFor('show').single['mode'], 'capsule');
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'capsule',
        });

        h.channel.calls.clear();
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.statusBar),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
        expect(h.channel.methods, <String>['hide', 'show']);
        payload = h.channel.payloadsFor('show').single;
        expect(payload['mode'], 'statusBar');
        expect((payload['lines'] as List<dynamic>).first['text'], '第一句');
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'statusBar',
        });
      },
    );

    test(
      'setDisplayMode(statusBar) with same mode while enabled is a no-op',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{
            'enabled': true,
            'mode': 'statusBar',
          },
        );
        h.player.setCurrent(_track(title: '同模式'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        await h.controller.attach();
        h.channel.calls.clear();
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.statusBar),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.channel.calls, isEmpty);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
        expect(h.controller.enabled.value, isTrue);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'statusBar',
        });
      },
    );

    test(
      'statusBar switch show failure disables and keeps statusBar',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'capsule'},
        );
        h.player.setCurrent(_track(title: '失败保留'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        await h.controller.attach();
        expect(h.channel.payloadsFor('show').single['mode'], 'capsule');
        h.channel.calls.clear();
        h.channel.showResult = false;
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.statusBar),
          MusicDesktopLyricsOutcome.failed,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.methods, <String>['hide', 'show']);
        expect(h.channel.payloadsFor('show').single['mode'], 'statusBar');
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': false,
          'mode': 'statusBar',
        });

        // 重新开启沿用 statusBar；随后切到 capsule 时 show 抛错仍保留新选择。
        h.channel.calls.clear();
        h.channel.showResult = true;
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.channel.payloadsFor('show').single['mode'], 'statusBar');
        h.channel.calls.clear();
        h.channel.showError = PlatformException(code: 'OVERLAY_FAILED');
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule),
          MusicDesktopLyricsOutcome.failed,
        );
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.methods, <String>['hide', 'show']);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': false,
          'mode': 'capsule',
        });
      },
    );

    test('native closed keeps statusBar mode', () async {
      final h = _harness(
        desktopLyrics: <String, dynamic>{'enabled': true, 'mode': 'statusBar'},
      );
      h.player.setCurrent(_track(title: '关闭保留'));
      h.lyricsStore.documents['t1'] = LrcDocument(
        lines: <LrcLine>[_line(100, '行')],
      );
      await h.controller.attach();
      h.channel.calls.clear();
      h.events.add(<String, dynamic>{'type': 'closed'});
      await _flush();
      expect(h.controller.enabled.value, isFalse);
      expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
      expect(h.channel.countOf('hide'), 1);
      expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
        'enabled': false,
        'mode': 'statusBar',
      });
      expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
      expect(h.channel.payloadsFor('show').single['mode'], 'statusBar');
    });

    test(
      'statusBar layout style fields trigger re-show with normalized values',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track(title: '布局'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.statusBar),
          MusicDesktopLyricsOutcome.disabled,
        );
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.channel.payloadsFor('show').single['mode'], 'statusBar');
        h.channel.calls.clear();

        h.appearance.desktopLyricsStyle.value = const MusicDesktopLyricsStyle(
          fontSize: 18,
          statusBarWidthFraction: 0.573,
          statusBarHorizontalOffset: 20.6,
          statusBarVerticalOffset: -3.4,
        );
        await _flush();
        expect(h.channel.countOf('show'), 1);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['mode'], 'statusBar');
        final style = payload['style'] as Map<String, dynamic>;
        expect(style['fontSize'], 18.0);
        expect(style['statusBarWidthFraction'], 0.57);
        expect(style['statusBarHorizontalOffset'], 21.0);
        expect(style['statusBarVerticalOffset'], -3.0);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'statusBar',
        });

        // 规范化后相同的布局字段变化跳过 show（mapEquals 覆盖新字段）。
        h.channel.calls.clear();
        h.appearance.desktopLyricsStyle.value = const MusicDesktopLyricsStyle(
          fontSize: 18,
          statusBarWidthFraction: 0.5701,
          statusBarHorizontalOffset: 21.2,
          statusBarVerticalOffset: -3.4,
        );
        await _flush();
        expect(h.channel.countOf('show'), 0);

        // 任一布局字段实际变化都重发 show，并继续携带 statusBar。
        for (final styleValue in <MusicDesktopLyricsStyle>[
          const MusicDesktopLyricsStyle(
            fontSize: 18,
            statusBarWidthFraction: 0.7,
            statusBarHorizontalOffset: 21.0,
            statusBarVerticalOffset: -3.0,
          ),
          const MusicDesktopLyricsStyle(
            fontSize: 18,
            statusBarWidthFraction: 0.7,
            statusBarHorizontalOffset: -12.0,
            statusBarVerticalOffset: -3.0,
          ),
          const MusicDesktopLyricsStyle(
            fontSize: 18,
            statusBarWidthFraction: 0.7,
            statusBarHorizontalOffset: -12.0,
            statusBarVerticalOffset: 4.0,
          ),
        ]) {
          h.channel.calls.clear();
          h.appearance.desktopLyricsStyle.value = styleValue;
          await _flush();
          expect(h.channel.countOf('show'), 1);
          final nextPayload = h.channel.payloadsFor('show').single;
          expect(nextPayload['mode'], 'statusBar');
          final nextStyle = nextPayload['style'] as Map<String, dynamic>;
          expect(
            nextStyle['statusBarWidthFraction'],
            styleValue.statusBarWidthFraction,
          );
          expect(
            nextStyle['statusBarHorizontalOffset'],
            styleValue.statusBarHorizontalOffset,
          );
          expect(
            nextStyle['statusBarVerticalOffset'],
            styleValue.statusBarVerticalOffset,
          );
        }
      },
    );
    test(
      'toggle off in statusBar mode hides and keeps statusBar persisted',
      () async {
        final h = _harness(
          desktopLyrics: <String, dynamic>{
            'enabled': true,
            'mode': 'statusBar',
          },
        );
        h.player.setCurrent(_track(title: '关闭状态栏'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        await h.controller.attach();
        expect(h.controller.enabled.value, isTrue);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
        h.channel.calls.clear();
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.disabled);
        expect(h.controller.enabled.value, isFalse);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
        expect(h.channel.countOf('hide'), 1);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': false,
          'mode': 'statusBar',
        });
      },
    );

    test(
      'enableAfterPermission continues with statusBar mode chosen before permission',
      () async {
        final h = _harness();
        h.channel.hasPermission = false;
        await h.controller.attach();
        h.channel.calls.clear();
        h.player.setCurrent(_track(title: '权限状态栏'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(500, '开始')],
        );
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.statusBar),
          MusicDesktopLyricsOutcome.disabled,
        );
        expect(h.channel.calls, isEmpty);
        expect(
          await h.controller.toggle(),
          MusicDesktopLyricsOutcome.permissionRequired,
        );
        expect(h.channel.countOf('requestPermission'), 1);
        expect(h.channel.countOf('show'), 0);
        expect(h.controller.enabled.value, isFalse);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
        h.channel.hasPermission = true;
        expect(
          await h.controller.enableAfterPermission(),
          MusicDesktopLyricsOutcome.enabled,
        );
        expect(h.controller.enabled.value, isTrue);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.statusBar);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['mode'], 'statusBar');
        expect((payload['lines'] as List<dynamic>).single['text'], '开始');
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'statusBar',
        });
      },
    );
  });

  group('display mode serialization', () {
    test(
      'setDisplayMode queued behind an in-flight show switches after activation',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track(title: '排队'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        final gate = Completer<void>();
        h.channel.showGate = gate;
        final enabling = h.controller.toggle();
        await _flush();
        expect(h.channel.countOf('show'), 1);
        final switching = h.controller.setDisplayMode(
          MusicDesktopLyricsMode.capsule,
        );
        await _flush();
        expect(h.channel.countOf('hide'), 0);
        gate.complete();
        expect(await enabling, MusicDesktopLyricsOutcome.enabled);
        expect(await switching, MusicDesktopLyricsOutcome.enabled);
        await _flush();
        final payloads = h.channel.payloadsFor('show');
        expect(payloads.map((payload) => payload['mode']).toList(), <String>[
          'panel',
          'capsule',
        ]);
        expect(h.channel.countOf('hide'), 1);
        expect(h.controller.enabled.value, isTrue);
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'capsule',
        });
      },
    );

    test('rapid consecutive setDisplayMode calls serialize in order', () async {
      final h = _harness();
      await h.controller.attach();
      h.player.setCurrent(_track(title: '连续切换'));
      h.lyricsStore.documents['t1'] = LrcDocument(
        lines: <LrcLine>[_line(100, '行')],
      );
      expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
      h.channel.calls.clear();
      final first = h.controller.setDisplayMode(MusicDesktopLyricsMode.capsule);
      final second = h.controller.setDisplayMode(MusicDesktopLyricsMode.panel);
      expect(await first, MusicDesktopLyricsOutcome.enabled);
      expect(await second, MusicDesktopLyricsOutcome.enabled);
      await _flush();
      expect(h.channel.methods, <String>['hide', 'show', 'hide', 'show']);
      expect(
        h.channel
            .payloadsFor('show')
            .map((payload) => payload['mode'])
            .toList(),
        <String>['capsule', 'panel'],
      );
      expect(h.controller.mode.value, MusicDesktopLyricsMode.panel);
      expect(h.controller.enabled.value, isTrue);
      expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
        'enabled': true,
        'mode': 'panel',
      });
    });

    test(
      'dispose during a mode switch completes safely without corrupting persistence',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track(title: '切换中释放'));
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        final savedBeforeSwitch = List<Map<String, dynamic>>.of(
          h.library.savedDesktopLyrics,
        );
        h.channel.calls.clear();
        final gate = Completer<void>();
        h.channel.showGate = gate;
        final switching = h.controller.setDisplayMode(
          MusicDesktopLyricsMode.capsule,
        );
        await _flush();
        expect(h.channel.countOf('show'), 1);
        h.controller.dispose();
        await _flush();
        gate.complete();
        expect(await switching, MusicDesktopLyricsOutcome.failed);
        await _flush();
        expect(h.channel.methods.last, 'hide');
        expect(h.controller.mode.value, MusicDesktopLyricsMode.capsule);
        expect(h.library.savedDesktopLyrics, savedBeforeSwitch);
        expect(
          await h.controller.setDisplayMode(MusicDesktopLyricsMode.panel),
          MusicDesktopLyricsOutcome.failed,
        );
      },
    );
  });

  group('runtime synchronization', () {
    test(
      'player position and playing changes send update payloads while enabled',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();
        h.player.setPosition(const Duration(milliseconds: 1500));
        await _flush();
        expect(h.channel.payloadsFor('update').last, <String, dynamic>{
          'positionMs': 1500,
          'playing': false,
        });
        h.player.setPlaying(true);
        await _flush();
        expect(h.channel.payloadsFor('update').last, <String, dynamic>{
          'positionMs': 1500,
          'playing': true,
        });
        expect(h.channel.countOf('show'), 0);
        expect(h.channel.countOf('update'), 2);
      },
    );

    test(
      'switching tracks reloads lyrics and shows the new track payload',
      () async {
        final h = _harness();
        await h.controller.attach();
        final a = _track(id: 'a', title: 'A');
        final b = _track(id: 'b', title: 'B', artist: '歌手B', album: '');
        h.lyricsStore.documents['a'] = LrcDocument(
          lines: <LrcLine>[_line(100, 'A行')],
        );
        h.lyricsStore.documents['b'] = LrcDocument(
          lines: <LrcLine>[
            _line(
              200,
              'B行',
              words: <LrcWord>[_word(200, 'B'), _word(400, '行')],
            ),
          ],
        );
        h.player.setCurrent(a, position: const Duration(milliseconds: 50));
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();
        h.player.setCurrent(b, position: const Duration(milliseconds: 250));
        await _flush();
        expect(h.channel.countOf('show'), 1);
        expect(h.lyricsStore.loadedTrackIds, <String>['a', 'b']);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['fallbackTitle'], 'B');
        expect(payload['fallbackSubtitle'], '歌手B');
        expect(payload['positionMs'], 250);
        final line = (payload['lines'] as List<dynamic>).single;
        expect(line['text'], 'B行');
        expect((line['words'] as List<dynamic>).length, 2);
      },
    );

    test('lyrics store changes reload the current track and re-show', () async {
      final h = _harness();
      await h.controller.attach();
      final track = _track(title: '变词');
      h.lyricsStore.documents['t1'] = LrcDocument(
        lines: <LrcLine>[_line(100, '旧词')],
      );
      h.player.setCurrent(track);
      expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
      h.channel.calls.clear();
      h.lyricsStore.documents['t1'] = LrcDocument(
        lines: <LrcLine>[_line(100, '新词')],
      );
      h.lyricsStore.changes.value++;
      await _flush();
      expect(h.channel.countOf('show'), 1);
      expect(h.lyricsStore.loadedTrackIds, <String>['t1', 't1']);
      final payload = h.channel.payloadsFor('show').single;
      expect((payload['lines'] as List<dynamic>).single['text'], '新词');
    });

    test(
      'desktop style changes re-show cached lyrics with the new style without reloading',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '样式')],
        );
        h.player.setCurrent(_track());
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();
        h.appearance.desktopLyricsStyle.value = const MusicDesktopLyricsStyle(
          fontSize: 28,
          baseColor: MusicLyricColor.pink,
          highlightColor: MusicLyricColor.cyan,
          gradientEndColor: MusicLyricColor.yellow,
          karaokeGradient: false,
          lineCount: 3,
          position: MusicDesktopLyricsPosition.bottom,
        );
        await _flush();
        expect(h.channel.countOf('show'), 1);
        expect(h.lyricsStore.loadedTrackIds, <String>['t1']);
        final payload = h.channel.payloadsFor('show').single;
        expect(payload['style'], <String, dynamic>{
          'baseColor': 0xFFFF8FB1,
          'highlightColor': 0xFF62E0E6,
          'highlightEndColor': 0xFFFFE36E,
          'fontSize': 28.0,
          'karaokeGradient': false,
          'lineCount': 3,
          'position': 'bottom',
          'statusBarWidthFraction': 0.6,
          'statusBarHorizontalOffset': 0.0,
          'statusBarVerticalOffset': 0.0,
        });
        expect((payload['lines'] as List<dynamic>).single['text'], '样式');
      },
    );

    test(
      'fullscreen lyrics style changes never trigger show and unchanged desktop payload is skipped',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '样式')],
        );
        h.player.setCurrent(_track());
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();

        // 全屏歌词面板样式（字体/字号/颜色/渐变/对齐/透明度）与桌面样式独立：
        // 修改全屏样式不得触发原生 show / update。
        h.appearance.lyricsStyle.value = const MusicLyricsStyle(
          fontFamily: MusicLyricFontFamily.serif,
          fontSize: MusicLyricFontSize.large,
          alignment: MusicLyricAlignment.right,
          backgroundTransparency: 0.5,
          baseColor: MusicLyricColor.pink,
          highlightColor: MusicLyricColor.cyan,
          karaokeGradient: false,
        );
        await _flush();
        expect(h.channel.countOf('show'), 0);
        expect(h.channel.countOf('update'), 0);

        // 桌面样式通知但规范化后原生载荷相同（20.4sp → 20sp）：跳过 show。
        h.appearance.desktopLyricsStyle.value = const MusicDesktopLyricsStyle(
          fontSize: 20.4,
        );
        await _flush();
        expect(h.channel.countOf('show'), 0);
        expect(h.channel.countOf('update'), 0);

        // 桌面样式实际变化才重发 show 并携带新样式。
        h.appearance.desktopLyricsStyle.value = h
            .appearance
            .desktopLyricsStyle
            .value
            .copyWith(baseColor: MusicLyricColor.pink);
        await _flush();
        expect(h.channel.countOf('show'), 1);
        final style =
            h.channel.payloadsFor('show').single['style']
                as Map<String, dynamic>;
        expect(style['baseColor'], 0xFFFF8FB1);
        expect(style['fontSize'], 20.0);
        expect(style['highlightEndColor'], 0xFFFFFFFF);
      },
    );

    test(
      'every desktop style field change triggers a re-show with the new style',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        h.player.setCurrent(_track());
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();

        const base = MusicDesktopLyricsStyle(fontSize: 24);
        final steps = <(MusicDesktopLyricsStyle, String, Object?)>[
          (base, 'fontSize', 24.0),
          (
            base.copyWith(baseColor: MusicLyricColor.pink),
            'baseColor',
            0xFFFF8FB1,
          ),
          (
            base.copyWith(
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
            ),
            'highlightColor',
            0xFF62E0E6,
          ),
          (
            base.copyWith(
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
              gradientEndColor: MusicLyricColor.yellow,
            ),
            'highlightEndColor',
            0xFFFFE36E,
          ),
          (
            base.copyWith(
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
              gradientEndColor: MusicLyricColor.yellow,
              karaokeGradient: false,
            ),
            'karaokeGradient',
            false,
          ),
          (
            base.copyWith(
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
              gradientEndColor: MusicLyricColor.yellow,
              karaokeGradient: false,
              lineCount: 1,
            ),
            'lineCount',
            1,
          ),
          (
            base.copyWith(
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
              gradientEndColor: MusicLyricColor.yellow,
              karaokeGradient: false,
              lineCount: 3,
            ),
            'lineCount',
            3,
          ),
          (
            base.copyWith(
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
              gradientEndColor: MusicLyricColor.yellow,
              karaokeGradient: false,
              lineCount: 3,
              position: MusicDesktopLyricsPosition.center,
            ),
            'position',
            'center',
          ),
          (
            base.copyWith(
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
              gradientEndColor: MusicLyricColor.yellow,
              karaokeGradient: false,
              lineCount: 3,
              position: MusicDesktopLyricsPosition.bottom,
            ),
            'position',
            'bottom',
          ),
          (
            base.copyWith(
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
              gradientEndColor: MusicLyricColor.yellow,
              karaokeGradient: false,
              lineCount: 3,
              position: MusicDesktopLyricsPosition.bottom,
              statusBarWidthFraction: 0.75,
            ),
            'statusBarWidthFraction',
            0.75,
          ),
          (
            base.copyWith(
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
              gradientEndColor: MusicLyricColor.yellow,
              karaokeGradient: false,
              lineCount: 3,
              position: MusicDesktopLyricsPosition.bottom,
              statusBarHorizontalOffset: 24,
            ),
            'statusBarHorizontalOffset',
            24.0,
          ),
          (
            base.copyWith(
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
              gradientEndColor: MusicLyricColor.yellow,
              karaokeGradient: false,
              lineCount: 3,
              position: MusicDesktopLyricsPosition.bottom,
              statusBarVerticalOffset: -4,
            ),
            'statusBarVerticalOffset',
            -4.0,
          ),
        ];
        var expectedShows = 0;
        for (final (style, key, value) in steps) {
          h.appearance.desktopLyricsStyle.value = style;
          await _flush();
          expectedShows++;
          expect(h.channel.countOf('show'), expectedShows, reason: key);
          final styleMap =
              h.channel.payloadsFor('show').last['style']
                  as Map<String, dynamic>;
          expect(styleMap[key], value, reason: '$key -> $value');
        }
      },
    );

    test(
      'clearing the current track hides the overlay but keeps enabled',
      () async {
        final h = _harness();
        await h.controller.attach();
        final track = _track(title: '停');
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        h.player.setCurrent(track);
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();
        h.player.setCurrent(null);
        await _flush();
        expect(h.channel.countOf('hide'), 1);
        expect(h.channel.countOf('update'), 0);
        expect(h.controller.enabled.value, isTrue);
        expect(h.library.savedDesktopLyrics.last, <String, dynamic>{
          'enabled': true,
          'mode': 'panel',
        });

        h.channel.calls.clear();
        h.player.setCurrent(track, position: const Duration(milliseconds: 400));
        await _flush();
        expect(h.channel.countOf('show'), 1);
        expect(h.lyricsStore.loadedTrackIds, <String>['t1', 't1']);
        expect(h.channel.payloadsFor('show').single['positionMs'], 400);
      },
    );

    test(
      'player, lyrics and style changes are ignored while disabled',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.channel.calls.clear();
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        h.player.setCurrent(
          _track(),
          position: const Duration(milliseconds: 500),
        );
        h.player.setPlaying(true);
        h.lyricsStore.changes.value++;
        h.appearance.lyricsStyle.value = const MusicLyricsStyle(
          fontSize: MusicLyricFontSize.large,
        );
        h.appearance.desktopLyricsStyle.value = const MusicDesktopLyricsStyle(
          fontSize: 30,
        );
        await _flush();
        expect(h.channel.calls, isEmpty);
        expect(h.library.savedDesktopLyrics, isEmpty);
        expect(h.controller.enabled.value, isFalse);
      },
    );

    test('update and hide channel failures are swallowed', () async {
      final h = _harness();
      await h.controller.attach();
      h.player.setCurrent(_track());
      expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
      h.channel.updateError = PlatformException(code: 'UPDATE_FAILED');
      h.player.setPosition(const Duration(seconds: 2));
      await _flush();
      expect(h.channel.countOf('update'), 1);
      h.channel.hideError = MissingPluginException('gone');
      await h.controller.disable();
      expect(h.controller.enabled.value, isFalse);
      expect(h.channel.countOf('hide'), 1);
    });

    test('stale lyric load for a previous track is discarded', () async {
      final h = _harness();
      await h.controller.attach();
      h.lyricsStore.documents['a'] = LrcDocument(
        lines: <LrcLine>[_line(100, 'A')],
      );
      h.lyricsStore.documents['b'] = LrcDocument(
        lines: <LrcLine>[_line(100, 'B')],
      );
      h.lyricsStore.documents['c'] = LrcDocument(
        lines: <LrcLine>[_line(100, 'C')],
      );
      h.player.setCurrent(_track(id: 'a', title: 'A'));
      expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
      h.channel.calls.clear();
      final gateB = Completer<void>();
      h.lyricsStore.loadGates['b'] = gateB;
      h.player.setCurrent(_track(id: 'b', title: 'B'));
      await _flush();
      expect(h.lyricsStore.loadedTrackIds.last, 'b');
      h.player.setCurrent(_track(id: 'c', title: 'C'));
      await _flush();
      // 串行队列：B 的慢加载完成后发现当前已是 C，丢弃 B；随后 C 才 show。
      expect(h.channel.countOf('show'), 0);
      gateB.complete();
      await _flush();
      expect(h.channel.countOf('show'), 1);
      final payload = h.channel.payloadsFor('show').single;
      expect(payload['fallbackTitle'], 'C');
      expect((payload['lines'] as List<dynamic>).single['text'], 'C');
      expect(h.lyricsStore.loadedTrackIds, <String>['a', 'b', 'c']);
    });

    test(
      'native closed event disables, persists false and forces hide',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();
        h.events.add(<String, dynamic>{'type': 'closed'});
        await _flush();
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.countOf('hide'), 1);
        expect(h.channel.methods.last, 'hide');
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.countOf('show'), 1);
      },
    );

    test('malformed and errored native events are ignored', () async {
      final h = _harness();
      await h.controller.attach();
      h.player.setCurrent(_track());
      expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
      h.channel.calls.clear();
      h.events.addError(StateError('stream boom'));
      h.events.add('closed');
      h.events.add(null);
      h.events.add(<String, dynamic>{'type': 'other'});
      h.events.add(<String, dynamic>{'kind': 'closed'});
      await _flush();
      expect(h.controller.enabled.value, isTrue);
      expect(h.channel.countOf('hide'), 0);
      expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
        <String, dynamic>{'enabled': true, 'mode': 'panel'},
      ]);
    });
  });

  group('dispose', () {
    test(
      'dispose hides a shown overlay, is idempotent and blocks further channel calls',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        final savedBefore = List<Map<String, dynamic>>.of(
          h.library.savedDesktopLyrics,
        );
        h.channel.calls.clear();
        h.controller.dispose();
        await _flush();
        expect(h.channel.countOf('hide'), 1);
        expect(h.events.cancelCount, 1);
        h.controller.dispose();
        await _flush();
        expect(h.channel.countOf('hide'), 1);
        expect(h.events.cancelCount, 1);

        h.channel.calls.clear();
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.failed);
        expect(
          await h.controller.enableAfterPermission(),
          MusicDesktopLyricsOutcome.failed,
        );
        await h.controller.disable();
        await h.controller.attach();
        h.player.setPosition(const Duration(seconds: 5));
        h.player.setPlaying(true);
        h.player.setCurrent(_track(id: 't2'));
        h.lyricsStore.changes.value++;
        h.appearance.lyricsStyle.value = const MusicLyricsStyle(
          fontSize: MusicLyricFontSize.large,
        );
        h.appearance.desktopLyricsStyle.value = const MusicDesktopLyricsStyle(
          fontSize: 30,
        );
        h.events.add(<String, dynamic>{'type': 'closed'});
        await _flush();
        expect(h.channel.calls, isEmpty);
        expect(h.events.listenCount, 1);
        expect(h.library.savedDesktopLyrics, savedBefore);
      },
    );

    test(
      'dispose without a shown overlay still forces hide and cancels events',
      () async {
        final h = _harness();
        await h.controller.attach();
        expect(h.events.listenCount, 1);
        h.channel.calls.clear();
        h.controller.dispose();
        await _flush();
        expect(h.channel.countOf('hide'), 1);
        expect(h.channel.methods, <String>['hide']);
        expect(h.events.cancelCount, 1);
        h.controller.dispose();
        await _flush();
        expect(h.channel.countOf('hide'), 1);
        expect(h.events.cancelCount, 1);
      },
    );
  });

  group('serialization and race guards', () {
    test(
      'dispose while show is in flight hides after show completes',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        final gate = Completer<void>();
        h.channel.showGate = gate;
        final enabling = h.controller.toggle();
        await _flush();
        expect(h.channel.countOf('show'), 1);
        h.controller.dispose();
        await _flush();
        expect(h.channel.countOf('hide'), 0);
        gate.complete();
        expect(await enabling, MusicDesktopLyricsOutcome.failed);
        await _flush();
        expect(h.channel.countOf('hide'), greaterThanOrEqualTo(1));
        expect(h.channel.methods.last, 'hide');
        expect(h.channel.countOf('show'), 1);
      },
    );

    test(
      'clearing the track while show is in flight hides after show',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.lyricsStore.documents['t1'] = LrcDocument(
          lines: <LrcLine>[_line(100, '行')],
        );
        h.player.setCurrent(_track());
        final gate = Completer<void>();
        h.channel.showGate = gate;
        final enabling = h.controller.toggle();
        await _flush();
        expect(h.channel.countOf('show'), 1);
        h.player.setCurrent(null);
        await _flush();
        gate.complete();
        expect(await enabling, MusicDesktopLyricsOutcome.enabled);
        await _flush();
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.countOf('show'), 1);
        expect(h.channel.countOf('hide'), greaterThanOrEqualTo(1));
        expect(h.channel.methods.last, 'hide');
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
        ]);
      },
    );

    test(
      'switching tracks while show is in flight shows latest without hide',
      () async {
        final h = _harness();
        await h.controller.attach();
        for (final id in <String>['a', 'b', 'c']) {
          h.lyricsStore.documents[id] = LrcDocument(
            lines: <LrcLine>[_line(100, id.toUpperCase())],
          );
        }
        h.player.setCurrent(_track(id: 'a', title: 'A'));
        expect(await h.controller.toggle(), MusicDesktopLyricsOutcome.enabled);
        h.channel.calls.clear();
        final gate = Completer<void>();
        h.channel.showGate = gate;
        h.player.setCurrent(_track(id: 'b', title: 'B'));
        await _flush();
        expect(h.channel.countOf('show'), 1);
        h.player.setCurrent(_track(id: 'c', title: 'C'));
        await _flush();
        expect(h.channel.countOf('show'), 1);
        gate.complete();
        await _flush();
        expect(h.channel.countOf('hide'), 0);
        expect(h.channel.countOf('show'), 2);
        final payloads = h.channel.payloadsFor('show');
        expect(payloads[0]['fallbackTitle'], 'B');
        expect(payloads[1]['fallbackTitle'], 'C');
        expect(h.controller.enabled.value, isTrue);
      },
    );

    test(
      'switching tracks during activation show follows latest track',
      () async {
        final h = _harness();
        await h.controller.attach();
        for (final id in <String>['a', 'b']) {
          h.lyricsStore.documents[id] = LrcDocument(
            lines: <LrcLine>[_line(100, id.toUpperCase())],
          );
        }
        h.player.setCurrent(_track(id: 'a', title: 'A'));
        final gate = Completer<void>();
        h.channel.showGate = gate;
        final enabling = h.controller.toggle();
        await _flush();
        expect(h.channel.countOf('show'), 1);
        h.player.setCurrent(_track(id: 'b', title: 'B'));
        await _flush();
        gate.complete();
        expect(await enabling, MusicDesktopLyricsOutcome.enabled);
        await _flush();
        expect(h.channel.countOf('hide'), 0);
        expect(h.channel.countOf('show'), 2);
        final payloads = h.channel.payloadsFor('show');
        expect(payloads[0]['fallbackTitle'], 'A');
        expect(payloads[1]['fallbackTitle'], 'B');
        expect(h.controller.enabled.value, isTrue);
      },
    );

    test('concurrent double toggle serializes enable then disable', () async {
      final h = _harness();
      await h.controller.attach();
      h.player.setCurrent(_track());
      h.channel.calls.clear();
      final gate = Completer<void>();
      h.channel.showGate = gate;
      final first = h.controller.toggle();
      final second = h.controller.toggle();
      await _flush();
      expect(h.channel.countOf('show'), 1);
      expect(h.channel.countOf('hide'), 0);
      gate.complete();
      expect(await first, MusicDesktopLyricsOutcome.enabled);
      expect(await second, MusicDesktopLyricsOutcome.disabled);
      await _flush();
      expect(h.controller.enabled.value, isFalse);
      expect(h.channel.methods, <String>['hasPermission', 'show', 'hide']);
      expect(h.channel.countOf('show'), 1);
      expect(h.channel.countOf('hide'), 1);
      expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
        <String, dynamic>{'enabled': true, 'mode': 'panel'},
        <String, dynamic>{'enabled': false, 'mode': 'panel'},
      ]);
    });

    test(
      'concurrent enableAfterPermission calls show once without hide',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        h.channel.calls.clear();
        final gate = Completer<void>();
        h.channel.showGate = gate;
        final first = h.controller.enableAfterPermission();
        final second = h.controller.enableAfterPermission();
        await _flush();
        expect(h.channel.countOf('show'), 1);
        gate.complete();
        expect(await first, MusicDesktopLyricsOutcome.enabled);
        expect(await second, MusicDesktopLyricsOutcome.enabled);
        await _flush();
        expect(h.controller.enabled.value, isTrue);
        expect(h.channel.methods, <String>['hasPermission', 'show']);
        expect(h.channel.countOf('hide'), 0);
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
        ]);
      },
    );

    test(
      'disabling while show is in flight hides after show completes',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        h.channel.calls.clear();
        final gate = Completer<void>();
        h.channel.showGate = gate;
        final enabling = h.controller.toggle();
        await _flush();
        expect(h.channel.countOf('show'), 1);
        final disabling = h.controller.disable();
        await _flush();
        expect(h.channel.countOf('hide'), 0);
        gate.complete();
        expect(await enabling, MusicDesktopLyricsOutcome.enabled);
        await disabling;
        await _flush();
        expect(h.controller.enabled.value, isFalse);
        expect(
          h.channel.methods.where((m) => m == 'show' || m == 'hide').toList(),
          <String>['show', 'hide'],
        );
        expect(h.channel.methods.last, 'hide');
      },
    );

    test(
      'native closed event during in-flight show ends disabled and hidden',
      () async {
        final h = _harness();
        await h.controller.attach();
        h.player.setCurrent(_track());
        h.channel.calls.clear();
        final gate = Completer<void>();
        h.channel.showGate = gate;
        final enabling = h.controller.toggle();
        await _flush();
        expect(h.channel.countOf('show'), 1);
        h.events.add(<String, dynamic>{'type': 'closed'});
        await _flush();
        gate.complete();
        expect(await enabling, MusicDesktopLyricsOutcome.enabled);
        await _flush();
        expect(h.controller.enabled.value, isFalse);
        expect(h.channel.countOf('show'), 1);
        expect(h.channel.countOf('hide'), 1);
        expect(h.channel.methods.last, 'hide');
        expect(h.library.savedDesktopLyrics, <Map<String, dynamic>>[
          <String, dynamic>{'enabled': true, 'mode': 'panel'},
          <String, dynamic>{'enabled': false, 'mode': 'panel'},
        ]);
      },
    );
  });
}
