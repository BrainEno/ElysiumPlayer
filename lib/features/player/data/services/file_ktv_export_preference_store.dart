import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../domain/services/mix_headroom_policy.dart';

/// Remembers the export-guard choice between app runs (round 70).
///
/// The take sheet offers 稳妥（限幅）/旧链（不限幅）; whatever the singer
/// picked last time is what the next sheet opens with. The stored JSON is
/// exactly `MixHeadroomPolicy.toJson` — one representation, one parser,
/// no second guessing.
class FileKtvExportPreferenceStore {
  const FileKtvExportPreferenceStore({this.resolveDirectory});

  /// Injectable for tests; production defaults to the app-support
  /// directory via path_provider.
  final Future<Directory> Function()? resolveDirectory;

  static const String fileName = 'ktv_export_preferences.json';

  Future<MixHeadroomPolicy> load() async {
    try {
      final file = await _preferenceFile();
      if (!await file.exists()) return MixHeadroomPolicy.defaultPolicy;
      final decoded = jsonDecode(await file.readAsString());
      return MixHeadroomPolicy.tryParse(decoded) ??
          MixHeadroomPolicy.defaultPolicy;
    } on Object {
      // A damaged preference file must never block an export: fall back
      // to the safe default.
      return MixHeadroomPolicy.defaultPolicy;
    }
  }

  Future<void> save(MixHeadroomPolicy policy) async {
    try {
      final file = await _preferenceFile();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(policy.toJson()),
        flush: true,
      );
    } on Object {
      // Best effort: failing to remember a preference is not worth
      // interrupting anyone's flow.
    }
  }

  Future<File> _preferenceFile() async {
    final resolver = resolveDirectory;
    final directory = resolver == null
        ? await getApplicationSupportDirectory()
        : await resolver();
    return File('${directory.path}${Platform.pathSeparator}$fileName');
  }
}
