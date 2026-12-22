import 'dart:convert';
import 'dart:io';

import 'package:charset/charset.dart' show gbk;
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music_lyrics.dart';

import 'support/temp_dir.dart';

const String _fixtureDir = 'test/fixtures/music/lyrics';

List<int> _fixture(String name) => File('$_fixtureDir/$name').readAsBytesSync();

Duration _ms(int value) => Duration(milliseconds: value);

List<(Duration, String)> _lines(LrcDocument doc) => [
  for (final line in doc.lines) (line.timestamp, line.text),
];

/// 手工拼装 UTF-16 字节（含可选 BOM），使用 codeUnits 保留代理对。
List<int> _utf16Bytes(
  String text, {
  required bool littleEndian,
  bool bom = true,
}) {
  final out = <int>[];
  if (bom) {
    out.addAll(littleEndian ? const [0xFF, 0xFE] : const [0xFE, 0xFF]);
  }
  for (final unit in text.codeUnits) {
    if (littleEndian) {
      out.add(unit & 0xFF);
      out.add((unit >> 8) & 0xFF);
    } else {
      out.add((unit >> 8) & 0xFF);
      out.add(unit & 0xFF);
    }
  }
  return out;
}

void main() {
  group('时间标签与歌词文本', () {
    test('解析 mm:ss、1/2/3 位小数（.5=500ms、.05=50ms、.005=5ms）', () {
      final doc = LrcParser.parse(
        '[00:00]零\n'
        '[00:01.5]十分位\n'
        '[00:02.05]厘秒\n'
        '[00:03.005]毫秒\n'
        '[01:02.34]一分零二\n'
        '[00:04:50]冒号厘秒\n'
        '[00:05:345]冒号毫秒\n'
        '[1:06]单位分钟\n',
      );
      expect(doc.synced, isTrue);
      expect(_lines(doc), [
        (_ms(0), '零'),
        (_ms(1500), '十分位'),
        (_ms(2050), '厘秒'),
        (_ms(3005), '毫秒'),
        (_ms(4500), '冒号厘秒'),
        (_ms(5345), '冒号毫秒'),
        (_ms(62340), '一分零二'),
        (_ms(66000), '单位分钟'),
      ]);
    });

    test('支持超过 59 的分钟与接近上限的时间戳', () {
      final doc = LrcParser.parse(
        '[60:00]一小时\n'
        '[120:30.25]两小时\n'
        '[999:59.999]上限\n'
        '[00:75.5]秒数超过 59 也按总秒数累加\n',
      );
      expect(_lines(doc), [
        (_ms(75500), '秒数超过 59 也按总秒数累加'),
        (_ms(3600000), '一小时'),
        (_ms(7230250), '两小时'),
        (_ms(59999999), '上限'),
      ]);
    });

    test('一行多个时间标签展开为多行并排序', () {
      final doc = LrcParser.parse(
        '[00:10.00][00:02.00]副歌\n'
        '[00:04.25][00:06.5]同一句\n'
        '[00:08]  中间  \n'
        '[00:12.00] [00:14.00] 空格标签\n',
      );
      expect(_lines(doc), [
        (_ms(2000), '副歌'),
        (_ms(4250), '同一句'),
        (_ms(6500), '同一句'),
        (_ms(8000), '中间'),
        (_ms(10000), '副歌'),
        (_ms(12000), '空格标签'),
        (_ms(14000), '空格标签'),
      ]);
      expect(doc.lines.length, 7);
      expect(doc.lines.every((line) => line.time == line.timestamp), isTrue);
    });

    test('剥离增强格式的内联 <mm:ss.xx> 时间标签', () {
      final doc = LrcParser.parse(
        '[00:10.00]<00:10.00>Hello <00:10.50>world\n'
        '[00:12.00]<00:12:25>中文<00:12.345>歌词\n'
        '[00:14.00]  保留 中间  空格 <00:14.00>结束  \n',
      );
      expect(_lines(doc), [
        (_ms(10000), 'Hello world'),
        (_ms(12000), '中文歌词'),
        (_ms(14000), '保留 中间  空格 结束'),
      ]);
    });

    test('空文本时间行保留作间奏占位但不参与高亮', () {
      final doc = LrcParser.parse(
        '[00:01.00]第一行\n'
        '[00:02.00]\n'
        '[00:03.00]   \n'
        '[00:04.00][00:05.00]\n'
        '[00:06.00]第三行\n',
      );
      expect(doc.lines.length, 6);
      expect(
        [for (final line in doc.lines) line.text],
        ['第一行', '', '', '', '', '第三行'],
      );
      expect(
        [for (final line in doc.lines) line.isBlank],
        [false, true, true, true, true, false],
      );
      expect(doc.lineIndexAt(_ms(0)), -1);
      expect(doc.lineIndexAt(_ms(500)), -1);
      expect(doc.lineIndexAt(_ms(1000)), 0);
      expect(doc.lineIndexAt(_ms(2500)), 0);
      expect(doc.lineIndexAt(_ms(5999)), 0);
      expect(doc.lineIndexAt(_ms(6000)), 5);
      expect(doc.lineAt(_ms(2500))!.text, '第一行');
      expect(doc.nextLineStart(-1), _ms(1000));
      expect(doc.nextLineStart(0), _ms(6000));
      expect(doc.nextLineStart(5), isNull);
      expect(doc.nextLineStart(99), isNull);

      final onlyBlank = LrcParser.parse('[00:05.00]   ');
      expect(onlyBlank.isEmpty, isFalse);
      expect(onlyBlank.lines.length, 1);
      expect(onlyBlank.lineAt(_ms(6000)), isNull);
      expect(onlyBlank.lineIndexAt(_ms(6000)), -1);
      expect(onlyBlank.nextLineStart(-1), isNull);
    });

    test('乱序标签稳定排序、相同时间戳保留输入顺序且查询取最后一行', () {
      final doc = LrcParser.parse(
        '[00:05.00]五\n'
        '[00:01.00]一A\n'
        '[00:03.00]三\n'
        '[00:01.00]一B\n'
        '[00:01.00]一A\n',
      );
      expect(_lines(doc), [
        (_ms(1000), '一A'),
        (_ms(1000), '一B'),
        (_ms(1000), '一A'),
        (_ms(3000), '三'),
        (_ms(5000), '五'),
      ]);
      expect(doc.lineIndexAt(_ms(999)), -1);
      expect(doc.lineIndexAt(_ms(1000)), 2);
      expect(doc.lineAt(_ms(1000)), doc.lines[2]);
      expect(doc.lineIndexAt(_ms(1001)), 2);
      expect(doc.lineIndexAt(_ms(3000)), 3);
      expect(doc.lineIndexAt(_ms(10000)), 4);
      expect(doc.lineAt(_ms(10000))!.text, '五');
      expect(doc.lineAt(_ms(100000))!.text, '五');
    });
  });

  group('元数据与 offset', () {
    test('解析 ti/ar/al/by/offset（不区分大小写、忽略未知标签与重复值）', () {
      final doc = LrcParser.parse(
        '[ti:标题]\n'
        '[TI:第二个标题]\n'
        '[ar:歌手]\n'
        '[al:专辑]\n'
        '[by:作者]\n'
        '[offset:+250]\n'
        '[re:编辑器]\n'
        '[ve:1.0]\n'
        '[length:03:20]\n'
        '[00:01.000]第一行\n',
      );
      expect(
        doc.metadata,
        const LrcMetadata(
          title: '标题',
          artist: '歌手',
          album: '专辑',
          by: '作者',
          offsetMs: 250,
        ),
      );
      expect(doc.title, '标题');
      expect(doc.artist, '歌手');
      expect(doc.album, '专辑');
      expect(doc.by, '作者');
      expect(doc.offsetMs, 250);
      expect(doc.effectiveOffset, _ms(250));
      expect(doc.metadata.isEmpty, isFalse);
      expect(_lines(doc), [(_ms(750), '第一行')]);
    });

    test('空标签被跳过，非空标签保留第一个值', () {
      final doc = LrcParser.parse(
        '[ti:]\n'
        '[ti: 真正的标题 ]\n'
        '[ar:甲]\n'
        '[ar:乙]\n',
      );
      expect(doc.title, '真正的标题');
      expect(doc.artist, '甲');
      expect(doc.album, isNull);
      expect(doc.by, isNull);
      expect(doc.offsetMs, 0);
      expect(doc.isEmpty, isTrue);
    });

    test('正 offset 让歌词提前（有效时间 = 原始时间 - offset）', () {
      final early = LrcParser.parse(
        '[offset:750]\n'
        '[00:01.00]A\n'
        '[00:02.00]B\n',
      );
      expect(_lines(early), [(_ms(250), 'A'), (_ms(1250), 'B')]);
      expect(early.offsetMs, 750);
      expect(early.lineIndexAt(_ms(0)), -1);
      expect(early.lineIndexAt(_ms(249)), -1);
      expect(early.lineAt(_ms(249)), isNull);
      expect(early.lineIndexAt(_ms(250)), 0);
      expect(early.lineIndexAt(_ms(1249)), 0);
      expect(early.lineIndexAt(_ms(1250)), 1);
      expect(early.lineAt(_ms(1250))!.text, 'B');
    });

    test('负 offset 让歌词延后', () {
      final late = LrcParser.parse(
        '[offset:-500]\n'
        '[00:01.00]A\n'
        '[00:02.00]B\n',
      );
      expect(_lines(late), [(_ms(1500), 'A'), (_ms(2500), 'B')]);
      expect(late.offsetMs, -500);
      expect(late.lineIndexAt(_ms(1499)), -1);
      expect(late.lineIndexAt(_ms(1500)), 0);
      expect(late.lineIndexAt(_ms(2000)), 0);
      expect(late.lineIndexAt(_ms(2500)), 1);
    });

    test('offset 出现在歌词之后仍生效，正 offset 允许负有效时间', () {
      final trailing = LrcParser.parse('[00:01.00]A\n[offset:250]\n');
      expect(trailing.lines.single.timestamp, _ms(750));

      final negative = LrcParser.parse(
        '[offset:1000]\n'
        '[00:00.50]A\n'
        '[00:01.00]B\n',
      );
      expect(_lines(negative), [(_ms(-500), 'A'), (_ms(0), 'B')]);
      expect(negative.lineIndexAt(_ms(-501)), -1);
      expect(negative.lineIndexAt(_ms(-500)), 0);
      expect(negative.lineIndexAt(Duration.zero), 1);
      expect(negative.lineIndexAt(_ms(10)), 1);
    });

    test('非法 offset（非整数、小数、空、超大）被忽略，后续合法值仍可用', () {
      final doc = LrcParser.parse(
        '[offset:abc]\n'
        '[offset:1.5]\n'
        '[offset:]\n'
        '[offset:999999999999]\n'
        '[offset:-999999999999]\n'
        '[offset:-500]\n'
        '[00:01.00]A\n',
      );
      expect(doc.offsetMs, -500);
      expect(doc.lines.single.timestamp, _ms(1500));
    });
  });

  group('非同步歌词、空输入与容错', () {
    test('没有时间标签的纯文本按非同步歌词解析', () {
      final doc = LrcParser.parse(
        '[ti:无时间标签]\n'
        '第一行\n'
        '\n'
        '  第二行  \n'
        '[Chorus]\n'
        '[unknown:tag]\n',
      );
      expect(doc.synced, isFalse);
      expect(doc.title, '无时间标签');
      expect(doc.isEmpty, isFalse);
      expect(_lines(doc), [
        (_ms(0), '第一行'),
        (_ms(0), '第二行'),
        (_ms(0), '[Chorus]'),
      ]);
      expect(doc.lineIndexAt(Duration.zero), -1);
      expect(doc.lineIndexAt(_ms(60000)), -1);
      expect(doc.activeIndexAt(_ms(60000)), -1);
      expect(doc.lineAt(Duration.zero), isNull);
      expect(doc.nextLineStart(0), isNull);
      expect(doc.nextLineStart(-1), isNull);
    });

    test('只有元数据的文档为空文档，但保留元数据', () {
      final doc = LrcParser.parse(
        '[ti:只有元数据]\n[ar:歌手]\n[re:x]\n[length:03:00]',
      );
      expect(doc.isEmpty, isTrue);
      expect(doc.synced, isTrue);
      expect(doc.lines, isEmpty);
      expect(doc.metadata, const LrcMetadata(title: '只有元数据', artist: '歌手'));
      expect(doc.lineAt(Duration.zero), isNull);
      expect(doc.lineIndexAt(_ms(1000)), -1);
      expect(doc.nextLineStart(-1), isNull);
    });

    test('空输入、纯空白、仅 BOM 或 NUL 都得到空文档', () {
      for (final input in [
        '',
        '   ',
        '\r\n\t \n\r',
        '\uFEFF',
        '\uFEFF  ',
        '\u0000\u0000',
      ]) {
        final doc = LrcParser.parse(input);
        expect(doc.isEmpty, isTrue, reason: 'input: ${input.codeUnits}');
        expect(doc.lines, isEmpty);
        expect(doc.metadata, const LrcMetadata());
        expect(doc.synced, isTrue);
        expect(doc.lineIndexAt(Duration.zero), -1);
        expect(doc.lineAt(Duration.zero), isNull);
      }
      expect(LrcParser.parseBytes(const <int>[]).isEmpty, isTrue);
      expect(LrcParser.parseBytes(const [0xEF, 0xBB, 0xBF]).isEmpty, isTrue);
      expect(LrcParser.parseBytes(const [0xFF, 0xFE]).isEmpty, isTrue);
      expect(LrcParser.parseBytes(const [0xFE, 0xFF]).isEmpty, isTrue);
      expect(decodeLrcBytes(const <int>[]), '');
    });

    test('兼容 CRLF、CR、LF 与字符串开头 BOM，并清理 NUL', () {
      final doc = LrcParser.parse(
        '\uFEFF[ti:CRLF TEST]\r\n'
        '[00:01.00]一\r\n'
        '[00:02.00]二\r'
        '[00:03.00]三  \n'
        '[00:04.00]末行\r\n',
      );
      expect(doc.title, 'CRLF TEST');
      expect(_lines(doc), [
        (_ms(1000), '一'),
        (_ms(2000), '二'),
        (_ms(3000), '三'),
        (_ms(4000), '末行'),
      ]);
      for (final line in doc.lines) {
        expect(line.text.contains('\r'), isFalse);
        expect(line.text.contains('\n'), isFalse);
      }

      final withNul = LrcParser.parse('[ti:AB\u0000C]\n[00:01.00]你\u0000好');
      expect(withNul.title, 'ABC');
      expect(withNul.lines.single.text, '你好');
    });

    test('已有同步歌词时忽略纯文本行、未知标签与畸形时间行', () {
      final doc = LrcParser.parse(
        '开头纯文本\n'
        '[00:01.00]有效一\n'
        '[re:编辑器]\n'
        '[xx:未知标签]\n'
        '[00:02.00.500]四个小数位\n'
        '[00:03.00 无效]\n'
        '[00:04.00]有效二\n'
        '中间纯文本\n'
        '[]\n'
        '[:]\n'
        '[00:xx]文字\n'
        '结尾纯文本\n',
      );
      expect(_lines(doc), [(_ms(1000), '有效一'), (_ms(4000), '有效二')]);
      expect(doc.synced, isTrue);
    });

    test('畸形括号字符串永不抛异常', () {
      const inputs = [
        '[',
        ']',
        '[]',
        '[:]',
        '[00:]',
        '[00:00',
        '[00:00.]',
        '[00:00.1234]',
        '[[00:01]]',
        '[00:01][',
        '[999999999999:00]',
        '[offset:999999999999999999999999]',
        '\u0000\uFEFF\r',
        '<00:01.00>',
        '[00:01.00]<00:01.00>',
      ];
      for (final input in inputs) {
        expect(
          () => LrcParser.parse(input),
          returnsNormally,
          reason: 'input: ${input.codeUnits}',
        );
      }
      expect(LrcParser.parse('[00:01.00]').lines.length, 1);
    });

    test('解析结果不可变且值相等', () {
      final doc = LrcParser.parse('[00:01.00]A');
      expect(
        () => doc.lines.add(const LrcLine(timestamp: Duration.zero, text: 'x')),
        throwsUnsupportedError,
      );
      expect(
        doc.lines.single,
        const LrcLine(timestamp: Duration(milliseconds: 1000), text: 'A'),
      );
      expect(doc.metadata, const LrcMetadata());
      expect(doc.lineAt(_ms(1000))!.time, _ms(1000));
      final same = LrcParser.parse('[00:01.00]A');
      expect(same.lines.single, doc.lines.single);
      expect(same.metadata, doc.metadata);
    });
  });

  group('编码探测', () {
    test('UTF-8 BOM 与无 BOM UTF-8（中文不被误判为 GBK）', () {
      const utf8Text = '[ti:标题]\n[00:01.00]你好\n';
      final bytes = <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(utf8Text)];
      final decoded = decodeLrcBytes(bytes);
      expect(decoded, utf8Text);
      expect(decoded.codeUnitAt(0), 0x5B);
      final doc = LrcParser.parseBytes(bytes);
      expect(doc.title, '标题');
      expect(doc.lines.single.text, '你好');

      expect(decodeLrcBytes(utf8.encode(utf8Text)), utf8Text);
      expect(LrcParser.decodeBytes(utf8.encode(utf8Text)), utf8Text);
    });

    test('UTF-16 LE/BE BOM 解码（含代理对 emoji、奇数字节容错）', () {
      const raw = '[ti:你好]\n[00:00.50]世界😀\n';
      final le = _utf16Bytes(raw, littleEndian: true);
      final be = _utf16Bytes(raw, littleEndian: false);
      expect(decodeLrcBytes(le), raw);
      expect(decodeLrcBytes(be), raw);

      final leDoc = LrcParser.parseBytes(le);
      expect(leDoc.title, '你好');
      expect(leDoc.lines.single.timestamp, _ms(500));
      expect(leDoc.lines.single.text, '世界😀');

      final beDoc = LrcParser.parseBytes(be);
      expect(beDoc.title, '你好');
      expect(beDoc.lines.single.text, '世界😀');

      expect(decodeLrcBytes([...le, 0x00]), raw);
    });

    test('无 BOM 非法 UTF-8 回退 GBK；非法字节兜底替换字符且永不抛异常', () {
      const raw = '[ti:月亮]\n[ar:歌手]\n[00:01.00]你问我爱你有多深\n';
      final bytes = gbk.encode(raw);
      expect(decodeLrcBytes(bytes), raw);
      final doc = LrcParser.parseBytes(bytes);
      expect(doc.title, '月亮');
      expect(doc.artist, '歌手');
      expect(doc.lines.single.text, '你问我爱你有多深');

      expect(decodeLrcBytes(const [0xD6, 0xD0]), '中');
      // 未完成的 GBK 首字节既非 UTF-8 也非合法 GBK → U+FFFD。
      expect(decodeLrcBytes(const [0x81]), '\uFFFD');
      expect(() => decodeLrcBytes(const [-1, 300, 256]), returnsNormally);
      expect(() => LrcParser.parseBytes(const [-1, 300, 256]), returnsNormally);
    });

    test('随机字节解析永不抛异常', () {
      var seed = 0x12345678;
      int next() {
        seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
        return seed;
      }

      for (var round = 0; round < 60; round++) {
        final length = next() % 257;
        final bytes = List<int>.generate(length, (_) => next() & 0xFF);
        expect(
          () => decodeLrcBytes(bytes),
          returnsNormally,
          reason: 'round $round length $length',
        );
        final doc = LrcParser.parseBytes(bytes);
        expect(doc, isA<LrcDocument>());
        expect(doc.lines, isA<List<LrcLine>>());
      }
    });
  });

  group('parseFile', () {
    test('读取 fixture，文件过大时只读前 512 KiB，错误路径返回 null', () async {
      final fixture = await LrcParser.parseFile('$_fixtureDir/basic_utf8.lrc');
      expect(fixture, isNotNull);
      expect(fixture!.title, '测试标题');
      expect(fixture.lines.length, 3);

      expect(
        await LrcParser.parseFile('$_fixtureDir/does_not_exist.lrc'),
        isNull,
      );
      expect(await LrcParser.parseFile(''), isNull);
      expect(await LrcParser.parseFile('   '), isNull);

      final temp = await Directory.systemTemp.createTemp('music_lyrics_test_');
      addTearDown(() => deleteTempDir(temp));
      final emptyPath = '${temp.path}/empty.lrc';
      File(emptyPath).writeAsStringSync('');
      final emptyDoc = await LrcParser.parseFile(emptyPath);
      expect(emptyDoc, isNotNull);
      expect(emptyDoc!.isEmpty, isTrue);

      expect(await LrcParser.parseFile(temp.path), isNull);

      final bigPath = '${temp.path}/big.lrc';
      final filler = 'padding line\n' * 50000;
      File(
        bigPath,
      ).writeAsStringSync('[ti:大文件]\n[00:01.00]可见\n$filler[00:02.00]超出\n');
      expect(File(bigPath).lengthSync(), greaterThan(LrcParser.maxFileBytes));
      final bigDoc = await LrcParser.parseFile(bigPath);
      expect(bigDoc, isNotNull);
      expect(bigDoc!.title, '大文件');
      expect(_lines(bigDoc), [(_ms(1000), '可见')]);
    });

    test('512 KiB 截断落在 UTF-8 多字节字符中间时不误走 GBK 回退', () async {
      final temp = await Directory.systemTemp.createTemp('music_lyrics_cut_');
      addTearDown(() => deleteTempDir(temp));
      final path = '${temp.path}/cut_utf8.lrc';
      final header = utf8.encode('[ti:截断测试]\n[00:01.00]可见歌词\n');
      // 让边界前的填充长度使 512 KiB 截断点落在 3 字节中文字符中间。
      var padCount = 0;
      while ((LrcParser.maxFileBytes - header.length - padCount) % 3 == 0) {
        padCount++;
      }
      final bytes = <int>[
        ...header,
        ...List<int>.filled(padCount, 0x20),
        ...utf8.encode('中' * ((LrcParser.maxFileBytes + 64) ~/ 3)),
      ];
      File(path).writeAsBytesSync(bytes);
      expect(File(path).lengthSync(), greaterThan(LrcParser.maxFileBytes));

      final doc = await LrcParser.parseFile(path);
      expect(doc, isNotNull);
      expect(doc!.title, '截断测试');
      expect(_lines(doc), [(_ms(1000), '可见歌词')]);
    });
  });

  group('fixture 文件', () {
    test('basic_utf8.lrc：元数据与 UTF-8 中文歌词', () {
      final doc = LrcParser.parseBytes(_fixture('basic_utf8.lrc'));
      expect(
        doc.metadata,
        const LrcMetadata(
          title: '测试标题',
          artist: '测试歌手',
          album: '测试专辑',
          by: '测试作者',
        ),
      );
      expect(_lines(doc), [
        (_ms(0), '故事的小黄花'),
        (_ms(5500), '从出生那年就飘着'),
        (_ms(12345), '童年的荡秋千'),
      ]);
    });

    test('gbk.lrc：无 BOM GBK 中文元数据与歌词', () {
      final bytes = _fixture('gbk.lrc');
      expect(() => utf8.decode(bytes), throwsFormatException);
      final doc = LrcParser.parseBytes(bytes);
      expect(doc.title, '测试歌曲');
      expect(doc.artist, '测试歌手');
      expect(_lines(doc), [(_ms(1000), '你问我爱你有多深'), (_ms(2500), '我爱你有几分')]);
    });

    test('multi_timestamp.lrc：多时间标签展开并排序', () {
      final doc = LrcParser.parseBytes(_fixture('multi_timestamp.lrc'));
      expect(_lines(doc), [
        (_ms(2000), '副歌重复'),
        (_ms(4250), '同一句'),
        (_ms(6500), '同一句'),
        (_ms(10000), '副歌重复'),
      ]);
    });

    test('offset.lrc：正 offset 提前显示', () {
      final doc = LrcParser.parseBytes(_fixture('offset.lrc'));
      expect(doc.title, '偏移测试');
      expect(doc.offsetMs, 500);
      expect(_lines(doc), [(_ms(500), '提前半秒'), (_ms(1500), '第二行')]);
      expect(doc.lineIndexAt(_ms(499)), -1);
      expect(doc.lineIndexAt(_ms(500)), 0);
      expect(doc.lineIndexAt(_ms(1500)), 1);
    });

    test('plain.lrc：纯文本非同步歌词', () {
      final doc = LrcParser.parseBytes(_fixture('plain.lrc'));
      expect(doc.synced, isFalse);
      expect(doc.title, '无时间标签');
      expect(_lines(doc), [(_ms(0), '这是一首没有时间标签的歌词'), (_ms(0), '第二行')]);
      expect(doc.lineAt(_ms(1000)), isNull);
      expect(doc.activeIndexAt(_ms(1000)), -1);
    });

    test('mixed.lrc：元数据在歌词后、内联标签、空行、重复时间戳', () {
      final doc = LrcParser.parseBytes(_fixture('mixed.lrc'));
      expect(doc.title, '混合样本');
      expect(doc.artist, '歌手');
      expect(doc.by, '制作者');
      expect(doc.offsetMs, 200);
      expect(_lines(doc), [
        (_ms(800), '副歌'),
        (_ms(1800), '内联标签'),
        (_ms(2800), '副歌'),
        (_ms(3800), ''),
        (_ms(4800), '重复'),
        (_ms(4800), '重复'),
        (_ms(5800), '重复'),
      ]);
      expect(doc.lineIndexAt(_ms(3799)), 2);
      expect(doc.lineIndexAt(_ms(3800)), 2);
      expect(doc.lineIndexAt(_ms(4799)), 2);
      expect(doc.lineIndexAt(_ms(4800)), 5);
      expect(doc.lineAt(_ms(5800))!.text, '重复');
      expect(doc.nextLineStart(2), _ms(4800));
    });

    test('utf8_bom.lrc：UTF-8 BOM 被剥离', () {
      final bytes = _fixture('utf8_bom.lrc');
      expect(bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
      final decoded = decodeLrcBytes(bytes);
      expect(decoded.codeUnitAt(0), 0x5B);
      final doc = LrcParser.parseBytes(bytes);
      expect(doc.title, 'BOM 测试');
      expect(_lines(doc), [(_ms(1000), '带 BOM 的歌词')]);
    });

    test('utf16le.lrc / utf16be.lrc：UTF-16 BOM 解码中文与 emoji', () {
      final leBytes = _fixture('utf16le.lrc');
      final beBytes = _fixture('utf16be.lrc');
      expect(leBytes.sublist(0, 2), [0xFF, 0xFE]);
      expect(beBytes.sublist(0, 2), [0xFE, 0xFF]);

      final leDoc = LrcParser.parseBytes(leBytes);
      expect(leDoc.title, 'UTF16LE');
      expect(leDoc.lines.single.timestamp, _ms(500));
      expect(leDoc.lines.single.text, '你好😀');

      final beDoc = LrcParser.parseBytes(beBytes);
      expect(beDoc.title, 'UTF16BE');
      expect(beDoc.lines.single.timestamp, _ms(500));
      expect(beDoc.lines.single.text, '你好😀');
    });
  });
}
