import 'package:xml/xml.dart';

import '../../../project/domain/models/lyric_document.dart';
import 'lyric_format_codec.dart';

/// Bidirectional W3C TTML / word-timed XML lyrics codec (`.ttml`).
///
/// Backed by a real XML parser (`package:xml`) to guarantee well-formedness,
/// namespace correctness, entity/CDATA decoding, nested `<span>` traversal,
/// and hierarchical time-container inheritance (`par` / `seq`).
class TtmlLyricCodec implements LyricFormatCodec {
  const TtmlLyricCodec();

  /// W3C TTML default XML namespace URI.
  static const String ttmlNamespace =
      'http:'
      '//www.w3.org/ns/ttml';

  /// W3C TTML Metadata (`ttm:`) XML namespace URI.
  static const String ttmNamespace =
      'http:'
      '//www.w3.org/ns/ttml#metadata';

  /// W3C TTML Parameter (`ttp:`) XML namespace URI.
  static const String ttpNamespace =
      'http:'
      '//www.w3.org/ns/ttml#parameter';

  /// XML namespace URI for `xml:lang` and `xml:space`.
  static const String xmlNamespace =
      'http:'
      '//www.w3.org/XML/1998/namespace';

  @override
  LyricFileFormat get format => LyricFileFormat.ttml;

  @override
  LyricParseResult parse(String input, {String defaultLanguage = 'und'}) {
    final cleaned = LyricFormatRegistry.stripUtf8Bom(input).trim();
    final diagnostics = <LyricFormatDiagnostic>[];

    if (cleaned.isEmpty) {
      diagnostics.add(
        const LyricFormatDiagnostic(
          lineNumber: 1,
          severity: LyricDiagnosticSeverity.error,
          code: 'TTML_EMPTY_INPUT',
          message: 'TTML input is empty',
        ),
      );
      return LyricParseResult(
        document: LyricDocument(language: defaultLanguage, lines: const []),
        detectedFormat: LyricFileFormat.ttml,
        metadata: const LyricFormatMetadata(),
        diagnostics: diagnostics,
      );
    }

    final XmlDocument xmlDoc;
    try {
      xmlDoc = XmlDocument.parse(cleaned);
    } on XmlException catch (e) {
      diagnostics.add(
        LyricFormatDiagnostic(
          lineNumber: e is XmlParserException ? e.line : 1,
          severity: LyricDiagnosticSeverity.error,
          code: 'TTML_MALFORMED_XML',
          message: 'Failed to parse TTML XML: ${e.message}',
        ),
      );
      return LyricParseResult(
        document: LyricDocument(language: defaultLanguage, lines: const []),
        detectedFormat: LyricFileFormat.ttml,
        metadata: const LyricFormatMetadata(),
        diagnostics: diagnostics,
      );
    }

    final root = xmlDoc.rootElement;
    if (root.name.local.toLowerCase() != 'tt') {
      diagnostics.add(
        LyricFormatDiagnostic(
          lineNumber: 1,
          severity: LyricDiagnosticSeverity.error,
          code: 'TTML_MISSING_ROOT',
          message:
              'Expected <tt> root element but found <${root.name.qualified}>',
        ),
      );
      return LyricParseResult(
        document: LyricDocument(language: defaultLanguage, lines: const []),
        detectedFormat: LyricFileFormat.ttml,
        metadata: const LyricFormatMetadata(),
        diagnostics: diagnostics,
      );
    }

    // Check ttp:timeBase attribute for unsupported non-media time bases.
    final timeBase = _getAttr(root, local: 'timeBase', namespace: ttpNamespace);
    if (timeBase != null &&
        timeBase.trim().isNotEmpty &&
        timeBase.trim().toLowerCase() != 'media') {
      diagnostics.add(
        LyricFormatDiagnostic(
          lineNumber: 1,
          severity: LyricDiagnosticSeverity.error,
          code: 'TTML_UNSUPPORTED_TIME_BASE',
          message:
              'Unsupported ttp:timeBase="$timeBase"; only "media" is supported',
        ),
      );
      return LyricParseResult(
        document: LyricDocument(language: defaultLanguage, lines: const []),
        detectedFormat: LyricFileFormat.ttml,
        metadata: const LyricFormatMetadata(),
        diagnostics: diagnostics,
      );
    }

    final language =
        _getAttr(root, local: 'lang', namespace: xmlNamespace) ??
        _getAttr(root, local: 'lang');

    // Parse <head>/<metadata> for title / copyright / agent metadata.
    String? title;
    final extraTags = <String, String>{};
    final headEl = _firstChildByLocal(root, 'head');
    if (headEl != null) {
      for (final metaEl in headEl.descendants.whereType<XmlElement>()) {
        final local = metaEl.name.local.toLowerCase();
        if (local == 'title') {
          final raw = metaEl.innerText.trim();
          if (raw.isNotEmpty) title ??= raw;
        } else if (local == 'desc' || local == 'copyright') {
          final raw = metaEl.innerText.trim();
          if (raw.isNotEmpty) extraTags[local] = raw;
        }
      }
    }

    final lines = <LyricLine>[];
    final bodyEl = _firstChildByLocal(root, 'body');
    if (bodyEl != null) {
      final rootCtx = _TimeContext(
        containerBegin: Duration.zero,
        containerEnd: null,
        timeContainer: _parseTimeContainer(bodyEl, diagnostics),
      );
      final bodyInterval = _resolveElementInterval(
        element: bodyEl,
        parent: rootCtx,
        seqCursor: Duration.zero,
        diagnostics: diagnostics,
        requireBegin: false,
      );
      final bodyCtx = _TimeContext(
        containerBegin: bodyInterval.begin ?? Duration.zero,
        containerEnd: bodyInterval.end,
        timeContainer: rootCtx.timeContainer,
      );

      _walkContainer(
        element: bodyEl,
        parentCtx: bodyCtx,
        lines: lines,
        diagnostics: diagnostics,
      );
    }

    lines.sort((a, b) => a.startTime.compareTo(b.startTime));

    final metadata = LyricFormatMetadata(
      title: title,
      language: language,
      extraTags: extraTags,
    );

    return LyricParseResult(
      document: LyricDocument(
        language: (language != null && language.isNotEmpty)
            ? language
            : defaultLanguage,
        lines: lines,
        metadata: metadata.toDocumentMetadata(),
      ),
      detectedFormat: LyricFileFormat.ttml,
      metadata: metadata,
      diagnostics: diagnostics,
    );
  }

  @override
  String serialize(
    LyricDocument document, {
    LyricSerializeOptions options = const LyricSerializeOptions(),
  }) {
    final sep = options.lineSeparator;
    final meta = options.metadata ?? LyricFormatMetadata.fromDocument(document);
    final lang = (meta.language ?? document.language).isNotEmpty
        ? (meta.language ?? document.language)
        : 'und';
    final shift = options.applyGlobalOffset
        ? (meta.offset ?? document.globalOffset)
        : null;

    final hasTitle = meta.title != null && meta.title!.isNotEmpty;
    final hasChorus = document.lines.any((l) => l.isChorus);
    final needsTtmNs = hasTitle || hasChorus;

    final builder = XmlBuilder();
    builder.processing('xml', 'version="1.0" encoding="UTF-8"');
    builder.element(
      'tt',
      namespaceUri: ttmlNamespace,
      namespaceUris: {null: ttmlNamespace, if (needsTtmNs) 'ttm': ttmNamespace},
      attributes: {'xml:lang': lang},
      nest: () {
        if (hasTitle) {
          builder.element(
            'head',
            nest: () {
              builder.element(
                'metadata',
                nest: () {
                  builder.element(
                    'title',
                    namespaceUri: ttmNamespace,
                    nest: meta.title!,
                  );
                },
              );
            },
          );
        }
        builder.element(
          'body',
          nest: () {
            builder.element(
              'div',
              nest: () {
                for (final line in document.lines) {
                  final start = LyricFormatRegistry.applyOffset(
                    line.startTime,
                    shift,
                  );
                  final end = LyricFormatRegistry.applyOffset(
                    line.endTime,
                    shift,
                  );
                  final safeEnd = end > start
                      ? end
                      : start + const Duration(milliseconds: 200);
                  builder.element(
                    'p',
                    attributes: {
                      'begin': formatTtmlTime(start),
                      'end': formatTtmlTime(safeEnd),
                      if (line.isChorus) 'ttm:role': 'chorus',
                    },
                    nest: () {
                      if (options.includeWordTimings && line.words.isNotEmpty) {
                        for (var i = 0; i < line.words.length; i++) {
                          final w = line.words[i];
                          final ws = LyricFormatRegistry.applyOffset(
                            w.start,
                            shift,
                          );
                          final we = LyricFormatRegistry.applyOffset(
                            w.end,
                            shift,
                          );
                          final safeWe = we >= ws ? we : ws;
                          builder.element(
                            'span',
                            attributes: {
                              'begin': formatTtmlTime(ws),
                              'end': formatTtmlTime(safeWe),
                            },
                            nest: () => _writeTextWithBreaks(builder, w.text),
                          );
                          if (i + 1 < line.words.length &&
                              _needsInterSpanSpace(
                                w.text,
                                line.words[i + 1].text,
                              )) {
                            builder.text(' ');
                          }
                        }
                      } else {
                        _writeTextWithBreaks(builder, line.text);
                      }
                    },
                  );
                }
              },
            );
          },
        );
      },
    );

    final xmlString = builder.buildDocument().toXmlString(
      pretty: true,
      indent: '  ',
      newLine: sep,
      preserveWhitespace: (node) =>
          node is XmlElement &&
          (node.name.local == 'p' || node.name.local == 'span'),
    );
    return xmlString;
  }

  void _walkContainer({
    required XmlElement element,
    required _TimeContext parentCtx,
    required List<LyricLine> lines,
    required List<LyricFormatDiagnostic> diagnostics,
  }) {
    var seqCursor = parentCtx.containerBegin;

    for (final child in element.childElements) {
      final local = child.name.local.toLowerCase();
      if (local == 'div') {
        final divContainer = _parseTimeContainer(child, diagnostics);
        final divInterval = _resolveElementInterval(
          element: child,
          parent: parentCtx,
          seqCursor: seqCursor,
          diagnostics: diagnostics,
          requireBegin: false,
        );
        final divBegin =
            divInterval.begin ??
            (parentCtx.timeContainer == _TimeContainerKind.seq
                ? seqCursor
                : parentCtx.containerBegin);
        final divEnd = _clampEnd(divInterval.end, parentCtx.containerEnd);
        final divCtx = _TimeContext(
          containerBegin: divBegin,
          containerEnd: divEnd,
          timeContainer: divContainer,
        );
        _walkContainer(
          element: child,
          parentCtx: divCtx,
          lines: lines,
          diagnostics: diagnostics,
        );
        if (parentCtx.timeContainer == _TimeContainerKind.seq &&
            divEnd != null) {
          seqCursor = divEnd;
        }
      } else if (local == 'p') {
        final pContainer = _parseTimeContainer(child, diagnostics);
        final pInterval = _resolveElementInterval(
          element: child,
          parent: parentCtx,
          seqCursor: seqCursor,
          diagnostics: diagnostics,
          requireBegin: true,
        );
        if (pInterval.begin == null) continue;

        final pBegin = pInterval.begin!;
        final pEnd = _clampEnd(
          pInterval.end ?? pBegin + const Duration(seconds: 3),
          parentCtx.containerEnd,
        )!;
        final safePEnd = pEnd > pBegin
            ? pEnd
            : pBegin + const Duration(milliseconds: 200);

        final pCtx = _TimeContext(
          containerBegin: pBegin,
          containerEnd: safePEnd,
          timeContainer: pContainer,
        );

        final words = <LyricWordTiming>[];
        final textBuf = StringBuffer();
        _extractParagraphContent(
          parent: child,
          ctx: pCtx,
          textBuf: textBuf,
          words: words,
          diagnostics: diagnostics,
        );

        final plainText = _normalizeParagraphText(textBuf.toString());
        if (plainText.isNotEmpty) {
          final role =
              (_getAttr(child, local: 'role', namespace: ttmNamespace) ??
                      _getAttr(child, local: 'role') ??
                      _getAttr(child, local: 'songPart') ??
                      '')
                  .toLowerCase();
          final isChorus = role.contains('chorus');

          lines.add(
            LyricLine(
              text: plainText,
              startTime: pBegin,
              endTime: safePEnd,
              isChorus: isChorus,
              words: words,
              confidenceSource: LyricConfidenceSource.unscored,
              confidence: unscoredConfidencePlaceholder,
            ),
          );
        }

        if (parentCtx.timeContainer == _TimeContainerKind.seq) {
          seqCursor = safePEnd;
        }
      }
    }
  }

  void _extractParagraphContent({
    required XmlElement parent,
    required _TimeContext ctx,
    required StringBuffer textBuf,
    required List<LyricWordTiming> words,
    required List<LyricFormatDiagnostic> diagnostics,
  }) {
    var seqCursor = ctx.containerBegin;
    final useAbsoluteChildTimes = _detectAbsoluteChildTimes(parent, ctx);

    for (final node in parent.children) {
      if (node is XmlText) {
        textBuf.write(_collapseXmlTextWhitespace(node.value));
      } else if (node is XmlCDATA) {
        textBuf.write(node.value);
      } else if (node is XmlElement) {
        final local = node.name.local.toLowerCase();
        if (local == 'br') {
          textBuf.write('\n');
          continue;
        }
        if (local == 'span') {
          final spanContainer = _parseTimeContainer(node, diagnostics);
          final spanInterval = _resolveSpanInterval(
            span: node,
            parent: ctx,
            seqCursor: seqCursor,
            diagnostics: diagnostics,
            useAbsoluteChildTimes: useAbsoluteChildTimes,
          );
          final effectiveBegin =
              spanInterval.begin ??
              (ctx.inheritedFromTimedSpan ? ctx.containerBegin : null);
          final effectiveEnd =
              spanInterval.end ??
              (ctx.inheritedFromTimedSpan ? ctx.containerEnd : null);
          final childCtx = _TimeContext(
            containerBegin: effectiveBegin ?? ctx.containerBegin,
            containerEnd: effectiveEnd ?? ctx.containerEnd,
            timeContainer: spanContainer,
            inheritedFromTimedSpan: effectiveBegin != null,
          );

          final hasNestedSpan = node.childElements.any(
            (e) => e.name.local.toLowerCase() == 'span',
          );
          if (hasNestedSpan) {
            _extractParagraphContent(
              parent: node,
              ctx: childCtx,
              textBuf: textBuf,
              words: words,
              diagnostics: diagnostics,
            );
          } else {
            final spanTextBuf = StringBuffer();
            for (final sn in node.children) {
              if (sn is XmlText) {
                spanTextBuf.write(_collapseXmlTextWhitespace(sn.value));
              } else if (sn is XmlCDATA) {
                spanTextBuf.write(sn.value);
              } else if (sn is XmlElement &&
                  sn.name.local.toLowerCase() == 'br') {
                spanTextBuf.write('\n');
              }
            }
            final rawSpanText = spanTextBuf.toString();
            final trimmedWord = rawSpanText.trim();
            textBuf.write(rawSpanText);

            if (trimmedWord.isNotEmpty && effectiveBegin != null) {
              final wBegin = effectiveBegin;
              final rawWEnd = effectiveEnd ?? ctx.containerEnd ?? wBegin;
              final wEnd = rawWEnd >= wBegin ? rawWEnd : wBegin;
              words.add(
                LyricWordTiming(text: trimmedWord, start: wBegin, end: wEnd),
              );
            }
          }

          if (ctx.timeContainer == _TimeContainerKind.seq &&
              effectiveEnd != null) {
            seqCursor = effectiveEnd;
          }
        }
      }
    }
  }

  _TimeContainerKind _parseTimeContainer(
    XmlElement element,
    List<LyricFormatDiagnostic> diagnostics,
  ) {
    final raw = _getAttr(element, local: 'timeContainer');
    if (raw == null || raw.trim().isEmpty) return _TimeContainerKind.par;
    switch (raw.trim().toLowerCase()) {
      case 'par':
        return _TimeContainerKind.par;
      case 'seq':
        return _TimeContainerKind.seq;
      default:
        diagnostics.add(
          LyricFormatDiagnostic(
            lineNumber: 1,
            severity: LyricDiagnosticSeverity.warning,
            code: 'TTML_UNSUPPORTED_TIME_CONTAINER',
            message:
                'Unsupported timeContainer="$raw" on <${element.name.local}>; '
                'falling back to "par"',
          ),
        );
        return _TimeContainerKind.par;
    }
  }

  ({Duration? begin, Duration? end}) _resolveElementInterval({
    required XmlElement element,
    required _TimeContext parent,
    required Duration seqCursor,
    required List<LyricFormatDiagnostic> diagnostics,
    required bool requireBegin,
  }) {
    final rawBegin = _getAttr(element, local: 'begin');
    final rawEnd = _getAttr(element, local: 'end');
    final rawDur = _getAttr(element, local: 'dur');

    final parsedBegin = _parseTimeAttr(rawBegin, 'begin', diagnostics);
    final parsedEnd = _parseTimeAttr(rawEnd, 'end', diagnostics);
    final parsedDur = _parseTimeAttr(rawDur, 'dur', diagnostics);

    Duration? absBegin;
    if (parent.timeContainer == _TimeContainerKind.seq) {
      absBegin = seqCursor + (parsedBegin ?? Duration.zero);
    } else if (parsedBegin != null) {
      absBegin = _resolveRelativeOrAbsolute(
        rawValue: parsedBegin,
        parentBegin: parent.containerBegin,
        parentEnd: parent.containerEnd,
      );
    } else if (requireBegin) {
      diagnostics.add(
        LyricFormatDiagnostic(
          lineNumber: 1,
          severity: LyricDiagnosticSeverity.warning,
          code: 'TTML_MISSING_BEGIN',
          message: 'Skipped <${element.name.local}> without valid begin time',
        ),
      );
      return (begin: null, end: null);
    }

    Duration? absEnd;
    if (parsedEnd != null) {
      if (parent.timeContainer == _TimeContainerKind.seq) {
        absEnd = seqCursor + parsedEnd;
      } else {
        absEnd = _resolveRelativeOrAbsolute(
          rawValue: parsedEnd,
          parentBegin: parent.containerBegin,
          parentEnd: parent.containerEnd,
        );
      }
    } else if (parsedDur != null && absBegin != null) {
      absEnd = absBegin + parsedDur;
    }

    return (begin: absBegin, end: absEnd);
  }

  /// Determines whether direct timed `<span>` children under [parent] use
  /// absolute document-timeline timestamps (Apple Music / iTunes convention)
  /// or W3C TTML relative offsets from `ctx.containerBegin`.
  ///
  /// Evaluating this once per container prevents individual spans inside the
  /// same `<p>` from flipping between relative and absolute interpretation.
  bool _detectAbsoluteChildTimes(XmlElement parent, _TimeContext ctx) {
    if (ctx.timeContainer == _TimeContainerKind.seq) return false;
    if (ctx.containerBegin == Duration.zero) return true;

    final spanBegins = <Duration>[];
    final spanEnds = <Duration?>[];
    for (final child in parent.childElements) {
      if (child.name.local.toLowerCase() != 'span') continue;
      final b = _tryParseTimeSilently(_getAttr(child, local: 'begin'));
      final e = _tryParseTimeSilently(_getAttr(child, local: 'end'));
      if (b != null) {
        spanBegins.add(b);
        spanEnds.add(e);
      }
    }
    if (spanBegins.isEmpty) return false;

    // Any span starting strictly before parentBegin must be a relative offset.
    if (spanBegins.any((b) => b < ctx.containerBegin)) {
      return false;
    }

    final parentEnd = ctx.containerEnd;
    if (parentEnd == null) return true;

    // If treating spans as relative would push any span past parentEnd while
    // it fits within [containerBegin, parentEnd] as absolute, use absolute.
    for (var i = 0; i < spanBegins.length; i++) {
      final b = spanBegins[i];
      final e = spanEnds[i];
      if (b <= parentEnd && ctx.containerBegin + b > parentEnd) {
        return true;
      }
      if (e != null && e <= parentEnd && ctx.containerBegin + e > parentEnd) {
        return true;
      }
    }

    // If the first span starts right at parentBegin (and none start before it),
    // treat the container as absolute-timed spans.
    if (spanBegins.first == ctx.containerBegin) {
      return true;
    }

    return false;
  }

  Duration? _tryParseTimeSilently(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    return parseTtmlTime(raw);
  }

  ({Duration? begin, Duration? end}) _resolveSpanInterval({
    required XmlElement span,
    required _TimeContext parent,
    required Duration seqCursor,
    required List<LyricFormatDiagnostic> diagnostics,
    required bool useAbsoluteChildTimes,
  }) {
    final rawBegin = _getAttr(span, local: 'begin');
    final rawEnd = _getAttr(span, local: 'end');
    final rawDur = _getAttr(span, local: 'dur');

    final parsedBegin = _parseTimeAttr(rawBegin, 'begin', diagnostics);
    final parsedEnd = _parseTimeAttr(rawEnd, 'end', diagnostics);
    final parsedDur = _parseTimeAttr(rawDur, 'dur', diagnostics);

    Duration? absBegin;
    if (parent.timeContainer == _TimeContainerKind.seq) {
      absBegin = seqCursor + (parsedBegin ?? Duration.zero);
    } else if (parsedBegin != null) {
      absBegin = useAbsoluteChildTimes
          ? parsedBegin
          : parent.containerBegin + parsedBegin;
    } else if (parsedDur != null || parsedEnd != null) {
      absBegin = parent.containerBegin;
    }

    Duration? absEnd;
    if (parsedEnd != null) {
      if (parent.timeContainer == _TimeContainerKind.seq) {
        absEnd = seqCursor + parsedEnd;
      } else {
        absEnd = useAbsoluteChildTimes
            ? parsedEnd
            : parent.containerBegin + parsedEnd;
      }
    } else if (parsedDur != null && absBegin != null) {
      absEnd = absBegin + parsedDur;
    }

    if (absBegin != null &&
        parent.containerEnd != null &&
        absBegin > parent.containerEnd!) {
      diagnostics.add(
        LyricFormatDiagnostic(
          lineNumber: 1,
          severity: LyricDiagnosticSeverity.warning,
          code: 'TTML_SPAN_OUT_OF_BOUNDS',
          message:
              '<span> begin (${formatTtmlTime(absBegin)}) exceeds parent end '
              '(${formatTtmlTime(parent.containerEnd!)})',
        ),
      );
    }

    return (begin: absBegin, end: absEnd);
  }

  /// Resolves a TTML child timestamp against its parent container.
  ///
  /// Per W3C TTML, `par` children are relative to `parentBegin` (`parentBegin +
  /// rawValue`). Real-world Apple Music / iTunes TTML files, however, commonly
  /// encode absolute document-timeline timestamps on `<span>` inside `<p>`.
  /// When `parentBegin > 0`, if `rawValue >= parentBegin` and adding
  /// `parentBegin` would exceed `parentEnd` (or `rawValue` already falls inside
  /// `[parentBegin, parentEnd]`), treat `rawValue` as absolute; otherwise treat
  /// it as relative (`parentBegin + rawValue`).
  static Duration _resolveRelativeOrAbsolute({
    required Duration rawValue,
    required Duration parentBegin,
    required Duration? parentEnd,
  }) {
    if (parentBegin == Duration.zero) return rawValue;
    if (rawValue < parentBegin) {
      return parentBegin + rawValue;
    }
    if (parentEnd != null) {
      final asRelative = parentBegin + rawValue;
      if (rawValue <= parentEnd && asRelative > parentEnd) {
        return rawValue;
      }
      if (asRelative <= parentEnd) {
        return asRelative;
      }
      return rawValue;
    }
    return parentBegin + rawValue;
  }

  Duration? _parseTimeAttr(
    String? raw,
    String attrName,
    List<LyricFormatDiagnostic> diagnostics,
  ) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parsed = parseTtmlTime(raw);
    if (parsed == null) {
      diagnostics.add(
        LyricFormatDiagnostic(
          lineNumber: 1,
          severity: LyricDiagnosticSeverity.warning,
          code: 'TTML_INVALID_TIME_EXPRESSION',
          message: 'Invalid $attrName time expression: "$raw"',
        ),
      );
    }
    return parsed;
  }

  static Duration? _clampEnd(Duration? end, Duration? parentEnd) {
    if (end == null) return parentEnd;
    if (parentEnd == null) return end;
    return end <= parentEnd ? end : parentEnd;
  }

  static void _writeTextWithBreaks(XmlBuilder builder, String text) {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final segments = normalized.split('\n');
    for (var i = 0; i < segments.length; i++) {
      if (segments[i].isNotEmpty) {
        builder.text(segments[i]);
      }
      if (i + 1 < segments.length) {
        builder.element('br');
      }
    }
  }

  static String _collapseXmlTextWhitespace(String raw) =>
      raw.replaceAll(RegExp(r'[\r\n\t]+'), ' ');

  static String _normalizeParagraphText(String raw) {
    final lines = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    final normalized = lines
        .map((l) => l.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .where((l) => l.isNotEmpty)
        .join('\n');
    return normalized;
  }

  static XmlElement? _firstChildByLocal(XmlElement parent, String localName) {
    final target = localName.toLowerCase();
    for (final child in parent.childElements) {
      if (child.name.local.toLowerCase() == target) return child;
    }
    return null;
  }

  static String? _getAttr(
    XmlElement element, {
    required String local,
    String? namespace,
  }) {
    if (namespace != null) {
      final exact = element.getAttribute(local, namespaceUri: namespace);
      if (exact != null) return exact;
    }
    final target = local.toLowerCase();
    for (final attr in element.attributes) {
      if (attr.name.local.toLowerCase() == target) {
        if (namespace == null ||
            attr.name.namespaceUri == null ||
            attr.name.namespaceUri == namespace) {
          return attr.value;
        }
      }
    }
    return null;
  }

  /// Parses TTML clock-time (`HH:MM:SS.mmm`, `MM:SS.mmm`) or offset-time
  /// (`12.345s`, `1234ms`, `1.5m`, `0.5h`) expressions.
  static Duration? parseTtmlTime(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.endsWith('ms')) {
      final val = double.tryParse(trimmed.substring(0, trimmed.length - 2));
      if (val == null || val < 0) return null;
      return Duration(milliseconds: val.round());
    }
    if (trimmed.endsWith('s')) {
      final val = double.tryParse(trimmed.substring(0, trimmed.length - 1));
      if (val == null || val < 0) return null;
      return Duration(milliseconds: (val * 1000).round());
    }
    if (trimmed.endsWith('m')) {
      final val = double.tryParse(trimmed.substring(0, trimmed.length - 1));
      if (val == null || val < 0) return null;
      return Duration(milliseconds: (val * 60000).round());
    }
    if (trimmed.endsWith('h')) {
      final val = double.tryParse(trimmed.substring(0, trimmed.length - 1));
      if (val == null || val < 0) return null;
      return Duration(milliseconds: (val * 3600000).round());
    }

    final parts = trimmed.split(':');
    if (parts.length == 3) {
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final s = double.tryParse(parts[2]);
      if (h != null && m != null && s != null && h >= 0 && m >= 0 && s >= 0) {
        return Duration(hours: h, minutes: m, milliseconds: (s * 1000).round());
      }
    } else if (parts.length == 2) {
      final m = int.tryParse(parts[0]);
      final s = double.tryParse(parts[1]);
      if (m != null && s != null && m >= 0 && s >= 0) {
        return Duration(minutes: m, milliseconds: (s * 1000).round());
      }
    } else if (parts.length == 1) {
      final s = double.tryParse(parts[0]);
      if (s != null && s >= 0) {
        return Duration(milliseconds: (s * 1000).round());
      }
    }
    return null;
  }

  static String formatTtmlTime(Duration d) {
    final safe = d < Duration.zero ? Duration.zero : d;
    final totalMs = safe.inMilliseconds;
    final h = (totalMs ~/ 3600000).toString().padLeft(2, '0');
    final m = ((totalMs % 3600000) ~/ 60000).toString().padLeft(2, '0');
    final s = ((totalMs % 60000) ~/ 1000).toString().padLeft(2, '0');
    final ms = (totalMs % 1000).toString().padLeft(3, '0');
    return '$h:$m:$s.$ms';
  }

  static bool _needsInterSpanSpace(String a, String b) {
    if (a.isEmpty || b.isEmpty) return false;
    final last = a.runes.last;
    final first = b.runes.first;
    final asciiA = last >= 0x21 && last <= 0x7E;
    final asciiB = first >= 0x21 && first <= 0x7E;
    return asciiA && asciiB;
  }
}

enum _TimeContainerKind { par, seq }

class _TimeContext {
  final Duration containerBegin;
  final Duration? containerEnd;
  final _TimeContainerKind timeContainer;
  final bool inheritedFromTimedSpan;

  const _TimeContext({
    required this.containerBegin,
    required this.containerEnd,
    required this.timeContainer,
    this.inheritedFromTimedSpan = false,
  });
}
