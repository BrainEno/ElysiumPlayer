import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/lyric_format_codec.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/formats/ttml_lyric_codec.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';
import 'package:xml/xml.dart';

void main() {
  const codec = TtmlLyricCodec();

  group('TtmlLyricCodec XML namespace & well-formedness (P0-1)', () {
    test(
      'declares TTML and ttm namespaces when title and chorus are emitted',
      () {
        const doc = LyricDocument(
          language: 'en',
          metadata: {'title': 'Rock & Roll <Live> "2026"'},
          lines: [
            LyricLine(
              text: "Keep your eyes on the road & your hands upon the wheel",
              startTime: Duration(seconds: 5),
              endTime: Duration(seconds: 9),
              isChorus: true,
              words: [
                LyricWordTiming(
                  text: 'Keep',
                  start: Duration(seconds: 5),
                  end: Duration(seconds: 6),
                ),
                LyricWordTiming(
                  text: 'your',
                  start: Duration(seconds: 6),
                  end: Duration(seconds: 7),
                ),
                LyricWordTiming(
                  text: 'eyes',
                  start: Duration(seconds: 7),
                  end: Duration(seconds: 9),
                ),
              ],
            ),
          ],
        );

        final xmlString = codec.serialize(doc);

        // Validate with a real XML parser (not regex).
        final parsedXml = XmlDocument.parse(xmlString);
        final root = parsedXml.rootElement;
        expect(root.name.local, 'tt');
        expect(root.name.namespaceUri, TtmlLyricCodec.ttmlNamespace);
        expect(root.getAttribute('xmlns'), TtmlLyricCodec.ttmlNamespace);
        expect(root.getAttribute('xmlns:ttm'), TtmlLyricCodec.ttmNamespace);
        expect(root.getAttribute('xml:lang'), 'en');

        // Every prefixed element/attribute must resolve to a declared namespace.
        for (final el in parsedXml.descendants.whereType<XmlElement>()) {
          if (el.name.prefix != null && el.name.prefix != 'xml') {
            expect(el.name.namespaceUri, isNotNull);
          }
          for (final attr in el.attributes) {
            if (attr.name.prefix != null &&
                attr.name.prefix != 'xmlns' &&
                attr.name.prefix != 'xml') {
              expect(attr.name.namespaceUri, isNotNull);
            }
          }
        }

        // Round-trip through codec preserves title, language, chorus, words.
        final roundTrip = codec.parse(xmlString);
        expect(roundTrip.hasErrors, isFalse);
        expect(roundTrip.metadata.title, 'Rock & Roll <Live> "2026"');
        expect(roundTrip.document.language, 'en');
        expect(roundTrip.document.lines.length, 1);
        expect(roundTrip.document.lines.first.isChorus, isTrue);
        expect(roundTrip.document.lines.first.words.length, 3);
      },
    );

    test('omits unused xmlns:ttm when neither title nor chorus is present', () {
      const doc = LyricDocument(
        language: 'zh',
        lines: [
          LyricLine(
            text: '夜空中最亮的星\n请指引我靠近你',
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 5),
          ),
        ],
      );

      final xmlString = codec.serialize(doc);
      final parsedXml = XmlDocument.parse(xmlString);
      expect(
        parsedXml.rootElement.getAttribute('xmlns'),
        TtmlLyricCodec.ttmlNamespace,
      );
      expect(parsedXml.rootElement.getAttribute('xmlns:ttm'), isNull);

      final roundTrip = codec.parse(xmlString);
      expect(roundTrip.hasErrors, isFalse);
      expect(roundTrip.document.lines.single.text, '夜空中最亮的星\n请指引我靠近你');
    });
  });

  group('TtmlLyricCodec real XML parser reliability (P1-3)', () {
    test(
      'parses external W3C/Apple-style TTML with custom prefixes, reordered attributes, CDATA, and entities',
      () {
        const externalTtml = '''
<?xml version="1.0" encoding="UTF-8"?>
<t:tt xmlns:t="http://www.w3.org/ns/ttml"
      xmlns:meta="http://www.w3.org/ns/ttml#metadata"
      xml:lang="ja">
  <t:head>
    <t:metadata>
      <meta:title>星屑 &amp; &#x591C;&#x7A7A;</meta:title>
    </t:metadata>
  </t:head>
  <t:body>
    <t:div begin="00:00:10.000" end="00:00:30.000">
      <t:p meta:role="chorus" dur="4s" begin="2s"><![CDATA[君の名は <光>]]><t:br/>ずっと覚えてる</t:p>
    </t:div>
  </t:body>
</t:tt>
''';

        final parsed = codec.parse(externalTtml);
        expect(parsed.hasErrors, isFalse);
        expect(parsed.document.language, 'ja');
        expect(parsed.metadata.title, '星屑 & 夜空');
        expect(parsed.document.lines.length, 1);

        final line = parsed.document.lines.first;
        expect(line.isChorus, isTrue);
        // Parent div begin=10s + p begin=2s => 12s; dur=4s => 16s.
        expect(line.startTime, const Duration(seconds: 12));
        expect(line.endTime, const Duration(seconds: 16));
        expect(line.text, '君の名は <光>\nずっと覚えてる');
      },
    );

    test(
      'supports nested spans, relative span offsets, and seq timeContainer',
      () {
        const seqTtml = '''
<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xml:lang="en">
  <body>
    <div timeContainer="seq">
      <p dur="3s">
        <span begin="0s" dur="1.5s"><span>Hello</span></span>
        <span begin="1.5s" dur="1.5s">world</span>
      </p>
      <p dur="2s">Second sequential line</p>
    </div>
  </body>
</tt>
''';

        final parsed = codec.parse(seqTtml);
        expect(parsed.hasErrors, isFalse);
        expect(parsed.document.lines.length, 2);

        final l0 = parsed.document.lines[0];
        expect(l0.startTime, Duration.zero);
        expect(l0.endTime, const Duration(seconds: 3));
        expect(l0.words.length, 2);
        expect(l0.words[0].text, 'Hello');
        expect(l0.words[0].start, Duration.zero);
        expect(l0.words[0].end, const Duration(milliseconds: 1500));
        expect(l0.words[1].text, 'world');
        expect(l0.words[1].start, const Duration(milliseconds: 1500));
        expect(l0.words[1].end, const Duration(seconds: 3));

        final l1 = parsed.document.lines[1];
        expect(l1.startTime, const Duration(seconds: 3));
        expect(l1.endTime, const Duration(seconds: 5));
        expect(l1.text, 'Second sequential line');
      },
    );

    test(
      'distinguishes relative vs absolute span timestamps inside non-zero <p>',
      () {
        const relativeSpanTtml = '''
<tt xmlns="http://www.w3.org/ns/ttml" xml:lang="en">
  <body><div>
    <p begin="00:00:20.000" end="00:00:25.000">
      <span begin="0.5s" dur="1.5s">Relative</span>
      <span begin="2.0s" dur="2.0s">offset</span>
    </p>
    <p begin="00:00:30.000" end="00:00:34.000">
      <span begin="00:00:30.500" end="00:00:32.000">Absolute</span>
      <span begin="00:00:32.000" end="00:00:34.000">apple</span>
    </p>
  </div></body>
</tt>
''';

        final parsed = codec.parse(relativeSpanTtml);
        expect(parsed.hasErrors, isFalse);
        expect(parsed.document.lines.length, 2);

        // Relative spans inherit <p begin="20s">
        final rel = parsed.document.lines[0];
        expect(rel.words[0].start, const Duration(milliseconds: 20500));
        expect(rel.words[0].end, const Duration(milliseconds: 22000));
        expect(rel.words[1].start, const Duration(milliseconds: 22000));
        expect(rel.words[1].end, const Duration(milliseconds: 24000));

        // Absolute spans remain at 30.5s..34.0s
        final abs = parsed.document.lines[1];
        expect(abs.words[0].start, const Duration(milliseconds: 30500));
        expect(abs.words[0].end, const Duration(milliseconds: 32000));
        expect(abs.words[1].start, const Duration(milliseconds: 32000));
        expect(abs.words[1].end, const Duration(milliseconds: 34000));
      },
    );

    test(
      'emits structured diagnostics for malformed XML, unsupported timeContainer, and unsupported timeBase',
      () {
        final malformed = codec.parse('<tt><body><p begin="1s">unclosed');
        expect(malformed.hasErrors, isTrue);
        expect(
          malformed.diagnostics.any((d) => d.code == 'TTML_MALFORMED_XML'),
          isTrue,
        );

        final badBase = codec.parse(
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttp="http://www.w3.org/ns/ttml#parameter" '
          'ttp:timeBase="smpte"><body><div><p begin="1s">x</p></div></body></tt>',
        );
        expect(badBase.hasErrors, isTrue);
        expect(
          badBase.diagnostics.any(
            (d) => d.code == 'TTML_UNSUPPORTED_TIME_BASE',
          ),
          isTrue,
        );

        final badContainer = codec.parse(
          '<tt xmlns="http://www.w3.org/ns/ttml">'
          '<body><div timeContainer="excl"><p begin="1s" dur="2s">Hi</p></div></body>'
          '</tt>',
        );
        expect(
          badContainer.diagnostics.any(
            (d) => d.code == 'TTML_UNSUPPORTED_TIME_CONTAINER',
          ),
          isTrue,
        );
      },
    );
  });
}
