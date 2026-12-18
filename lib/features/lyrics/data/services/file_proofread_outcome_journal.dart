import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../../core/persistence/serial_write_queue.dart';
import '../../domain/proofreading/proofread_outcome_journal.dart';

/// File-backed [ProofreadOutcomeJournal]: a bounded, content-free log of
/// finished 一键校对 runs, kept beside the app's support data.
///
/// Mirrors the crash record store's rules: writes are serialized, parsing
/// fails closed, and a damaged file never turns into a thrown error at the
/// call site — the journal must not break the proofread run it describes.
class FileProofreadOutcomeJournal implements ProofreadOutcomeJournal {
  FileProofreadOutcomeJournal({
    required Future<Directory> Function() directory,
    this.capacity = 200,
  }) : _directory = directory;

  static const String fileName = 'proofread_outcomes.json';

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

  @override
  Future<List<ProofreadRunRecord>> loadRecent() async {
    await _writes.idle;
    return _read();
  }

  Future<List<ProofreadRunRecord>> _read() async {
    try {
      final file = await _file();
      if (!await file.exists()) return const [];
      final decoded = jsonDecode(await file.readAsString());
      final raw = decoded is Map ? decoded['records'] : null;
      if (raw is! List) return const [];
      return [for (final item in raw) ?ProofreadRunRecord.tryParse(item)];
    } on Object {
      // A damaged journal is not worth failing a proofread run over.
      return const [];
    }
  }

  @override
  Future<void> record(ProofreadRunRecord record) {
    final result = _writes.run(() => _append(record));
    // A failed write is reported to this caller only; the journal must not
    // fail the proofread run it describes.
    return result.then<void>((_) {}, onError: (Object _) {});
  }

  /// Forgets every saved record (the dialog's 清空记录).
  Future<void> clear() {
    final result = _writes.run(() async {
      final file = await _file();
      if (await file.exists()) await file.delete();
    });
    return result.then<void>((_) {}, onError: (Object _) {});
  }

  Future<void> _append(ProofreadRunRecord record) async {
    final records = await _read();
    // Newest first: prepending keeps the truncation trivial and matches
    // every consumer ("recent runs").
    final updated = <ProofreadRunRecord>[record, ...records];
    final trimmed = updated.length > capacity
        ? updated.sublist(0, capacity)
        : updated;
    final file = await _file();
    final payload = jsonEncode({
      'schemaVersion': 1,
      'records': [for (final item in trimmed) item.toJson()],
    });
    await file.writeAsString(payload, flush: true);
  }
}
