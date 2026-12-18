import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../../core/persistence/serial_write_queue.dart';
import '../../domain/online/source_health.dart';

/// File-backed history of [SourceHealthSnapshot]s: the last N self-check
/// runs of the online lyric sources, newest first.
///
/// Same fail-closed rules as the other JSON stores: a damaged file reads as
/// empty and never throws at the call site.
class FileSourceHealthStore {
  FileSourceHealthStore({
    required Future<Directory> Function() directory,
    this.capacity = 20,
  }) : _directory = directory;

  static const String fileName = 'source_health.json';

  final Future<Directory> Function() _directory;
  final int capacity;
  final SerialWriteQueue _writes = SerialWriteQueue();

  Future<File> _file() async {
    final directory = await _directory();
    await directory.create(recursive: true);
    final separator = directory.path.endsWith(Platform.pathSeparator)
        ? ''
        : Platform.pathSeparator;
    return File('${directory.path}$separator$fileName');
  }

  Future<List<SourceHealthSnapshot>> loadSnapshots() async {
    await _writes.idle;
    return _read();
  }

  Future<List<SourceHealthSnapshot>> _read() async {
    try {
      final file = await _file();
      if (!await file.exists()) return const [];
      final decoded = jsonDecode(await file.readAsString());
      final raw = decoded is Map ? decoded['snapshots'] : null;
      if (raw is! List) return const [];
      return [for (final item in raw) ?SourceHealthSnapshot.tryParse(item)];
    } on Object {
      return const [];
    }
  }

  Future<void> add(SourceHealthSnapshot snapshot) {
    final result = _writes.run(() => _append(snapshot));
    // Same rule as the outcome journal: the caller that queued the write
    // sees its failure; later writes still run.
    return result.then<void>((_) {}, onError: (Object _) {});
  }

  /// Forgets every saved snapshot (the dialog's 清空记录).
  Future<void> clear() {
    final result = _writes.run(() async {
      final file = await _file();
      if (await file.exists()) await file.delete();
    });
    return result.then<void>((_) {}, onError: (Object _) {});
  }

  Future<void> _append(SourceHealthSnapshot snapshot) async {
    final snapshots = await _read();
    final updated = <SourceHealthSnapshot>[snapshot, ...snapshots];
    final trimmed = updated.length > capacity
        ? updated.sublist(0, capacity)
        : updated;
    final file = await _file();
    final payload = jsonEncode({
      'schemaVersion': 1,
      'snapshots': [for (final item in trimmed) item.toJson()],
    });
    await file.writeAsString(payload, flush: true);
  }
}
