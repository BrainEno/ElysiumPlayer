import 'dart:convert';
import 'dart:io';

/// Audits production and test file/line counts grouped by feature directory
/// under `lib/features/*` and `test/features/*` with the active Git commit SHA
/// (#223).
///
/// Usage:
///   dart run tool/feature_coverage_audit.dart
///   dart run tool/feature_coverage_audit.dart --json
Future<void> main(List<String> args) async {
  final asJson = args.contains('--json');
  final commitSha = _gitHeadSha();
  final prodByFeature = _scanTree(Directory('lib/features'));
  final testByFeature = _scanTree(Directory('test/features'));

  final features = <String>{...prodByFeature.keys, ...testByFeature.keys}
    ..removeWhere((f) => f.isEmpty);
  final sortedFeatures = features.toList()..sort();

  final rows = <Map<String, Object?>>[];
  var totalProdFiles = 0;
  var totalProdLines = 0;
  var totalTestFiles = 0;
  var totalTestLines = 0;

  for (final feature in sortedFeatures) {
    final prod = prodByFeature[feature] ?? const _FeatureStats(0, 0);
    final test = testByFeature[feature] ?? const _FeatureStats(0, 0);
    totalProdFiles += prod.files;
    totalProdLines += prod.lines;
    totalTestFiles += test.files;
    totalTestLines += test.lines;
    final ratio = prod.lines == 0 ? 0.0 : test.lines / prod.lines;
    rows.add(<String, Object?>{
      'feature': feature,
      'prodFiles': prod.files,
      'prodLines': prod.lines,
      'testFiles': test.files,
      'testLines': test.lines,
      'testToProdLineRatio': double.parse(ratio.toStringAsFixed(2)),
    });
  }

  if (asJson) {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'commitSha': commitSha,
        'generatedAtUtc': DateTime.now().toUtc().toIso8601String(),
        'totals': <String, Object?>{
          'prodFiles': totalProdFiles,
          'prodLines': totalProdLines,
          'testFiles': totalTestFiles,
          'testLines': totalTestLines,
        },
        'features': rows,
      }),
    );
    return;
  }

  stdout.writeln('# Feature Coverage Audit (`$commitSha`)');
  stdout.writeln();
  stdout.writeln(
    '| Feature | Prod Files | Prod LOC | Test Files | Test LOC | Test/Prod Ratio |',
  );
  stdout.writeln('| --- | ---: | ---: | ---: | ---: | ---: |');
  for (final row in rows) {
    stdout.writeln(
      '| ${row['feature']} | ${row['prodFiles']} | ${row['prodLines']} | '
      '${row['testFiles']} | ${row['testLines']} | ${row['testToProdLineRatio']} |',
    );
  }
  final totalRatio = totalProdLines == 0
      ? 0.0
      : totalTestLines / totalProdLines;
  stdout.writeln(
    '| **Total** | **$totalProdFiles** | **$totalProdLines** | '
    '**$totalTestFiles** | **$totalTestLines** | **${totalRatio.toStringAsFixed(2)}** |',
  );
}

class _FeatureStats {
  final int files;
  final int lines;
  const _FeatureStats(this.files, this.lines);
}

Map<String, _FeatureStats> _scanTree(Directory root) {
  if (!root.existsSync()) return const <String, _FeatureStats>{};
  final counts = <String, List<int>>{};
  for (final entity in root.listSync(recursive: true, followLinks: false)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    final normalized = entity.path.replaceAll('\\', '/');
    final marker = root.path.replaceAll('\\', '/');
    final rel = normalized.startsWith('$marker/')
        ? normalized.substring(marker.length + 1)
        : normalized;
    final feature = rel.split('/').first;
    final lineCount = entity.readAsLinesSync().length;
    final acc = counts.putIfAbsent(feature, () => <int>[0, 0]);
    acc[0] += 1;
    acc[1] += lineCount;
  }
  return <String, _FeatureStats>{
    for (final kv in counts.entries)
      kv.key: _FeatureStats(kv.value[0], kv.value[1]),
  };
}

String _gitHeadSha() {
  try {
    final res = Process.runSync('git', const <String>[
      'rev-parse',
      '--short',
      'HEAD',
    ]);
    if (res.exitCode == 0) {
      return '${res.stdout}'.trim();
    }
  } on ProcessException {
    // Git binary unavailable in minimal test environments.
  }
  return 'unknown';
}
