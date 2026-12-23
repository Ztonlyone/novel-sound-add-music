import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_search_sort.dart';

MusicTrack _track(
  String id, {
  required String title,
  String artist = '',
  String album = '',
  String sourceName = '',
  int durationMs = 0,
  int addedAt = 0,
}) => MusicTrack(
  id: id,
  title: title,
  artist: artist,
  album: album,
  filePath: '/music/$id.mp3',
  sourceName: sourceName.isEmpty ? '$id.mp3' : sourceName,
  sizeBytes: 1,
  addedAt: addedAt,
  durationMs: durationMs,
);

void main() {
  group('music search', () {
    final tracks = <MusicTrack>[
      _track('t1', title: '晴天', artist: '周杰伦', album: '叶惠美'),
      _track('t2', title: '稻香', artist: '周杰伦', album: '魔杰座'),
      _track(
        't3',
        title: 'Shape of You',
        artist: 'Ed Sheeran',
        album: 'Divide',
        sourceName: 'shape_of_you.mp3',
      ),
    ];

    test('normalizeMusicSearchText folds case, width and whitespace', () {
      expect(normalizeMusicSearchText('  ＡＢＣ　 D  '), 'abc d');
      expect(normalizeMusicSearchText('Ed\u00A0Sheeran'), 'ed sheeran');
      expect(normalizeMusicSearchText('  晴天  '), '晴天');
      expect(normalizeMusicSearchText(''), '');
      expect(
        normalizeMusicSearchText(' 晴天，周杰伦·Shape-of_You! '),
        '晴天 周杰伦 shape of you',
      );
      expect(normalizeMusicSearchText('《夜曲》「A-Lin」'), '夜曲 a lin');
      expect(normalizeMusicSearchText('·，、。'), '');
    });

    test('matches Chinese and English queries case-insensitively', () {
      expect(matchesMusicTrackSearch(tracks[0], '晴天'), isTrue);
      expect(matchesMusicTrackSearch(tracks[0], '周杰伦'), isTrue);
      expect(matchesMusicTrackSearch(tracks[0], '叶惠美'), isTrue);
      expect(matchesMusicTrackSearch(tracks[0], 'shap'), isFalse);
      expect(matchesMusicTrackSearch(tracks[2], 'shape of'), isTrue);
      expect(matchesMusicTrackSearch(tracks[2], 'SHAPE OF'), isTrue);
      expect(matchesMusicTrackSearch(tracks[2], 'ＳＨＡＰＥ'), isTrue);
      expect(matchesMusicTrackSearch(tracks[2], 'ed sheeran'), isTrue);
      expect(matchesMusicTrackSearch(tracks[2], 'divide'), isTrue);
      expect(matchesMusicTrackSearch(tracks[2], 'shape_of_you'), isTrue);
      expect(matchesMusicTrackSearch(tracks[2], '晴天'), isFalse);
    });

    test('punctuation acts as a separator inside Chinese/English queries', () {
      expect(matchesMusicTrackSearch(tracks[0], '晴天，周杰伦'), isTrue);
      expect(matchesMusicTrackSearch(tracks[0], '晴天·周杰伦'), isTrue);
      expect(matchesMusicTrackSearch(tracks[1], '周杰伦，稻香'), isTrue);
      expect(matchesMusicTrackSearch(tracks[2], 'shape-of-you!'), isTrue);
      expect(matchesMusicTrackSearch(tracks[2], 'ed·sheeran'), isTrue);
      expect(matchesMusicTrackSearch(tracks[2], 'Shape_of_You'), isTrue);
      expect(matchesMusicTrackSearch(tracks[2], 'shape:you'), isTrue);
      expect(matchesMusicTrackSearch(tracks[0], '晴天，不存在'), isFalse);
      // 标点本身不参与匹配：纯标点等价于空查询。
      expect(matchesMusicTrackSearch(tracks[0], '·'), isTrue);
      expect(filterMusicTracks(tracks, '·'), hasLength(3));
    });

    test('multiple terms are ANDed and blank query matches all', () {
      expect(matchesMusicTrackSearch(tracks[0], '周杰伦 晴天'), isTrue);
      expect(matchesMusicTrackSearch(tracks[0], '晴天 稻香'), isFalse);
      expect(matchesMusicTrackSearch(tracks[1], '稻'), isTrue);
      expect(matchesMusicTrackSearch(tracks[0], '   '), isTrue);
      expect(filterMusicTracks(tracks, '').map((t) => t.id), [
        't1',
        't2',
        't3',
      ]);
      expect(filterMusicTracks(tracks, '周杰伦').map((t) => t.id), ['t1', 't2']);
      expect(filterMusicTracks(tracks, 'ED').map((t) => t.id), ['t3']);
      expect(filterMusicTracks(tracks, '不存在'), isEmpty);
    });

    test('filterMusicTracks returns a copy and does not mutate input', () {
      final copy = filterMusicTracks(tracks, '');
      expect(copy, isNot(same(tracks)));
      copy.removeAt(0);
      expect(tracks, hasLength(3));
      final filtered = filterMusicTracks(tracks, '晴天');
      expect(filtered.map((t) => t.id), ['t1']);
      filtered.clear();
      expect(tracks, hasLength(3));
    });
  });

  group('music sorting', () {
    test(
      'musicSortInitial handles Chinese pinyin, English, digits and symbols',
      () {
        expect(musicSortInitial('晴天'), 'Q');
        expect(musicSortInitial('七里香'), 'Q');
        expect(musicSortInitial('稻香'), 'D');
        expect(musicSortInitial('夜曲'), 'Y');
        expect(musicSortInitial('演员'), 'Y');
        expect(musicSortInitial('告白气球'), 'G');
        expect(musicSortInitial('后来'), 'H');
        expect(musicSortInitial('周杰伦'), 'Z');
        expect(musicSortInitial('邓紫棋'), 'D');
        expect(musicSortInitial('薛之谦'), 'X');
        expect(musicSortInitial('王菲'), 'W');
        expect(musicSortInitial('A-Lin'), 'A');
        expect(musicSortInitial('shape of you'), 'S');
        expect(musicSortInitial('ＡＢＣ'), 'A');
        expect(musicSortInitial('03 晴天'), 'Q');
        expect(musicSortInitial('《夜曲》'), 'Y');
        expect(musicSortInitial('2002年的第一场雪'), 'N');
        expect(musicSortInitial('123'), '#');
        expect(musicSortInitial('Ω'), '#');
        expect(musicSortInitial(''), '#');
        expect(musicSortInitial('   '), '#');
      },
    );

    test('non-GB2312 traditional and rare Han stay in # group', () {
      for (final ch in const [
        '說',
        '聽',
        '華',
        '臺',
        '覺',
        '謝',
        '蘇',
        '盧',
        '葉',
        '後',
        '㐀',
        '𠀀',
      ]) {
        expect(musicSortInitial(ch), '#', reason: ch);
      }
      expect(compareMusicSortText('㐀', '㐁'), isNot(0));
      expect(compareMusicSortText('㐁', '㐀'), greaterThan(0));
      expect(compareMusicSortText('㐀', '㐀'), 0);
      expect(compareMusicSortText('說', '聽'), greaterThan(0));
      expect(musicSortInitial('\uD800'), '#');
    });

    test(
      'negative durations are unknown-last and lone surrogates do not throw',
      () {
        final tracks = <MusicTrack>[
          _track('one', title: '一', durationMs: 1000),
          _track('three', title: '三', durationMs: 3000),
          _track('twoB', title: '二B', durationMs: 2000),
          _track('twoA', title: '二A', durationMs: 2000),
          _track('zero', title: '零', durationMs: 0),
          _track('neg', title: '负', durationMs: -5),
        ];
        expect(
          sortMusicTracks(
            tracks,
            MusicSortMode.durationShort,
          ).map((t) => t.id).toList(),
          ['one', 'twoA', 'twoB', 'three', 'neg', 'zero'],
        );
        expect(
          sortMusicTracks(
            tracks,
            MusicSortMode.durationLong,
          ).map((t) => t.id).toList(),
          ['three', 'twoA', 'twoB', 'one', 'neg', 'zero'],
        );
        expect(() => normalizeMusicSearchText('\uD800'), returnsNormally);
        expect(
          () => matchesMusicTrackSearch(tracks.first, '\uD800'),
          returnsNormally,
        );
        expect(
          sortMusicTracks(tracks, MusicSortMode.titleInitial),
          hasLength(6),
        );
      },
    );

    test('compareMusicSortText orders A-Z, # then empty', () {
      final values = <String>['', '123', '晴天', 'A-Lin', 'Ω', '稻香'];
      values.sort(compareMusicSortText);
      expect(values, ['A-Lin', '稻香', '晴天', '123', 'Ω', '']);
    });

    test(
      'titleInitial sorts by pinyin initial and groups deterministically',
      () {
        final tracks = <MusicTrack>[
          _track('d', title: '稻香'),
          _track('q2', title: '晴天'),
          _track('q1', title: '七里香'),
          _track('y1', title: '夜曲'),
          _track('y2', title: '演员'),
          _track('g', title: '告白气球'),
          _track('a', title: 'A-Lin 歌'),
          _track('n', title: '2002年的第一场雪'),
          _track('hash', title: '123'),
          _track('empty', title: ''),
        ];
        final sorted = sortMusicTracks(tracks, MusicSortMode.titleInitial);
        expect(sorted.map((t) => t.id).toList(), [
          'a',
          'd',
          'g',
          'n',
          'q1',
          'q2',
          'y2',
          'y1',
          'hash',
          'empty',
        ]);
        expect(tracks.first.id, 'd');
      },
    );

    test('artist sort groups by artist initial, title then stable index', () {
      final tracks = <MusicTrack>[
        _track('z', title: '晴天', artist: '周杰伦'),
        _track('d', title: '演员', artist: '邓紫棋'),
        _track('x', title: '丑八怪', artist: '薛之谦'),
        _track('empty', title: '无名', artist: ''),
        _track('num', title: '数字歌手', artist: '123'),
        _track('z2', title: '稻香', artist: '周杰伦'),
        _track('a', title: '歌', artist: 'A-Lin'),
      ];
      final sorted = sortMusicTracks(tracks, MusicSortMode.artist);
      expect(sorted.map((t) => t.id).toList(), [
        'a',
        'd',
        'x',
        'z2',
        'z',
        'num',
        'empty',
      ]);
    });

    test('album sort puts empty albums last and orders by album key', () {
      final tracks = <MusicTrack>[
        _track('none', title: '无专辑', album: ''),
        _track('c', title: 'C曲', album: 'C Album'),
        _track('a2', title: '爱', album: '爱'),
        _track('a1', title: 'A1', album: 'A Album'),
        _track('b', title: 'B曲', album: 'B Album'),
        _track('num', title: '数字专辑', album: '123'),
      ];
      final sorted = sortMusicTracks(tracks, MusicSortMode.album);
      expect(sorted.map((t) => t.id).toList(), [
        'a1',
        'a2',
        'b',
        'c',
        'num',
        'none',
      ]);
    });

    test('duration sorts ascending/descending with unknown durations last', () {
      final tracks = <MusicTrack>[
        _track('one', title: '一', durationMs: 1000),
        _track('three', title: '三', durationMs: 3000),
        _track('twoB', title: '二B', durationMs: 2000),
        _track('twoA', title: '二A', durationMs: 2000),
        _track('zero', title: '零', durationMs: 0),
      ];
      expect(
        sortMusicTracks(
          tracks,
          MusicSortMode.durationShort,
        ).map((t) => t.id).toList(),
        ['one', 'twoA', 'twoB', 'three', 'zero'],
      );
      expect(
        sortMusicTracks(
          tracks,
          MusicSortMode.durationLong,
        ).map((t) => t.id).toList(),
        ['three', 'twoA', 'twoB', 'one', 'zero'],
      );
    });

    test('recentlyAdded sorts descending with title/index ties', () {
      final tracks = <MusicTrack>[
        _track('old', title: '旧', addedAt: 1),
        _track('new', title: '新', addedAt: 5),
        _track('midB', title: 'B', addedAt: 3),
        _track('midA', title: 'A', addedAt: 3),
      ];
      expect(
        sortMusicTracks(
          tracks,
          MusicSortMode.recentlyAdded,
        ).map((t) => t.id).toList(),
        ['new', 'midA', 'midB', 'old'],
      );
    });

    test(
      'playlistOrder returns an unchanged copy and inputs are not mutated',
      () {
        final tracks = [_track('b', title: 'B'), _track('a', title: 'A')];
        final ordered = sortMusicTracks(tracks, MusicSortMode.playlistOrder);
        expect(ordered.map((t) => t.id), ['b', 'a']);
        expect(ordered, isNot(same(tracks)));
        final sorted = sortMusicTracks(tracks, MusicSortMode.titleInitial);
        expect(sorted.map((t) => t.id), ['a', 'b']);
        expect(tracks.map((t) => t.id), ['b', 'a']);
        expect(
          sortMusicTracks(const <MusicTrack>[], MusicSortMode.artist),
          isEmpty,
        );
      },
    );
  });
}
