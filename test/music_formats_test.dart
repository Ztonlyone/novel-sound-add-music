import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/music_formats.dart';

void main() {
  group('kSupportedAudioExtensions', () {
    test('matches the Media3 whitelist matrix', () {
      expect(kSupportedAudioExtensions, {
        'mp3',
        'flac',
        'm4a',
        'mp4',
        'm4b',
        'aac',
        'ogg',
        'oga',
        'opus',
        'wav',
      });
    });

    test('contains no leading dots or uppercase entries', () {
      for (final ext in kSupportedAudioExtensions) {
        expect(ext, ext.toLowerCase());
        expect(ext.startsWith('.'), isFalse);
        expect(ext, isNotEmpty);
      }
    });
  });

  group('canonicalAudioExtension', () {
    test('lowercases the extension of a file name', () {
      expect(canonicalAudioExtension('SONG.MP3'), 'mp3');
      expect(canonicalAudioExtension('x.FLAC'), 'flac');
      expect(canonicalAudioExtension('track.AAC'), 'aac');
      expect(canonicalAudioExtension('video.MP4'), 'mp4');
    });

    test('keeps known extensions unchanged', () {
      expect(canonicalAudioExtension('track.ogg'), 'ogg');
      expect(canonicalAudioExtension('song.flac'), 'flac');
      expect(canonicalAudioExtension('book.m4b'), 'm4b');
      expect(canonicalAudioExtension('voice.opus'), 'opus');
      expect(canonicalAudioExtension('track.wav'), 'wav');
      expect(canonicalAudioExtension('clip.m4a'), 'm4a');
    });

    test('maps the oga alias to ogg', () {
      expect(canonicalAudioExtension('track.oga'), 'ogg');
      expect(canonicalAudioExtension('track.OGA'), 'ogg');
    });

    test('returns unknown extensions lowercased without the dot', () {
      expect(canonicalAudioExtension('a.ape'), 'ape');
      expect(canonicalAudioExtension('a.WMA'), 'wma');
      expect(canonicalAudioExtension('a.flac2'), 'flac2');
    });

    test('returns empty string when there is no extension', () {
      expect(canonicalAudioExtension('noext'), '');
      expect(canonicalAudioExtension(''), '');
      expect(canonicalAudioExtension('   '), '');
      expect(canonicalAudioExtension('ape'), '');
    });

    test('accepts bare whitelisted extension tokens', () {
      expect(canonicalAudioExtension('mp3'), 'mp3');
      expect(canonicalAudioExtension('FLAC'), 'flac');
      expect(canonicalAudioExtension('oga'), 'ogg');
      expect(canonicalAudioExtension(' OGA '), 'ogg');
      expect(canonicalAudioExtension('noext'), '');
    });

    test('handles an extension that itself carries a leading dot', () {
      expect(canonicalAudioExtension('.mp3'), 'mp3');
      expect(canonicalAudioExtension('.MP3'), 'mp3');
      expect(canonicalAudioExtension('.oga'), 'ogg');
    });

    test('trims surrounding whitespace', () {
      expect(canonicalAudioExtension('  song.MP3  '), 'mp3');
      expect(canonicalAudioExtension('track. ogg'), 'ogg');
      expect(canonicalAudioExtension(' .FLAC '), 'flac');
    });

    test('uses the last dot and ignores dots in directories', () {
      expect(canonicalAudioExtension('a.b/c.mp3'), 'mp3');
      expect(canonicalAudioExtension('a.b.c/song.flac'), 'flac');
      expect(canonicalAudioExtension('dir.v1/dir.v2/noext'), '');
      expect(canonicalAudioExtension('C:\\music.v2\\track.OGG'), 'ogg');
    });

    test('handles trailing dots and multiple dots in the file name', () {
      expect(canonicalAudioExtension('song..mp3'), 'mp3');
      expect(canonicalAudioExtension('song.mp3.'), '');
      expect(canonicalAudioExtension('song.'), '');
    });
  });

  group('isSupportedAudioName', () {
    test('accepts every whitelisted extension regardless of case', () {
      for (final ext in kSupportedAudioExtensions) {
        expect(
          isSupportedAudioName('track.$ext'),
          isTrue,
          reason: 'expected .$ext to be supported',
        );
        expect(
          isSupportedAudioName('track.${ext.toUpperCase()}'),
          isTrue,
          reason: 'expected .${ext.toUpperCase()} to be supported',
        );
      }
      expect(isSupportedAudioName('晴天.FLAC'), isTrue);
      expect(isSupportedAudioName('track.oga'), isTrue);
      expect(isSupportedAudioName('track.OGA'), isTrue);
      expect(isSupportedAudioName('a.b/track.MP3'), isTrue);
      expect(isSupportedAudioName('  track.mp3  '), isTrue);
    });

    test('rejects formats outside the whitelist', () {
      expect(isSupportedAudioName('a.ape'), isFalse);
      expect(isSupportedAudioName('a.wma'), isFalse);
      expect(isSupportedAudioName('a.aiff'), isFalse);
      expect(isSupportedAudioName('a.aif'), isFalse);
      expect(isSupportedAudioName('a.flac2'), isFalse);
      expect(isSupportedAudioName('a.mpg'), isFalse);
      expect(isSupportedAudioName('a.mp3.bak'), isFalse);
    });

    test('rejects names without an extension or empty names', () {
      expect(isSupportedAudioName('noext'), isFalse);
      expect(isSupportedAudioName(''), isFalse);
      expect(isSupportedAudioName('   '), isFalse);
      expect(isSupportedAudioName('song.'), isFalse);
      // A dotless file name that happens to spell a supported extension is
      // still a file without an extension.
      expect(isSupportedAudioName('mp3'), isFalse);
      expect(isSupportedAudioName('FLAC'), isFalse);
      expect(isSupportedAudioName('oga'), isFalse);
    });
  });

  group('displayExtension', () {
    test('returns the lowercased extension for error messages', () {
      expect(displayExtension('song.ape'), 'ape');
      expect(displayExtension('song.APE'), 'ape');
      expect(displayExtension('track.flac'), 'flac');
      expect(displayExtension('track.oga'), 'ogg');
      expect(displayExtension('dir.v2/song.WMA'), 'wma');
      expect(displayExtension('  song.AIFF  '), 'aiff');
    });

    test('returns empty string when the name has no extension', () {
      expect(displayExtension('noext'), '');
      expect(displayExtension(''), '');
      expect(displayExtension('song.'), '');
    });
  });
}
