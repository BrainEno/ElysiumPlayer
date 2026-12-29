import 'dart:convert';
import 'dart:io';

import '../../../../core/persistence/serial_write_queue.dart';
import '../../domain/models/smart_playlist_models.dart';
import '../../domain/services/listening_analytics_engine.dart';

/// File-backed [SmartPlaylistStore] serialized through [SerialWriteQueue]
/// with atomic temp-file swap.
class FileSmartPlaylistStore implements SmartPlaylistStore {
  final File storageFile;
  final SerialWriteQueue _writeQueue = SerialWriteQueue();

  FileSmartPlaylistStore(this.storageFile);

  @override
  Future<List<SmartPlaylistDefinition>> loadCustomPlaylists() async {
    await _writeQueue.idle;
    return _readUnlocked();
  }

  @override
  Future<void> saveCustomPlaylist(SmartPlaylistDefinition playlist) {
    return _writeQueue.run(() async {
      final list = await _readUnlocked();
      final idx = list.indexWhere((p) => p.id == playlist.id);
      if (idx >= 0) {
        list[idx] = playlist;
      } else {
        list.add(playlist);
      }
      await _writeUnlocked(list);
    });
  }

  @override
  Future<void> deleteCustomPlaylist(String id) {
    return _writeQueue.run(() async {
      final list = await _readUnlocked()
        ..removeWhere((p) => p.id == id);
      await _writeUnlocked(list);
    });
  }

  Future<List<SmartPlaylistDefinition>> _readUnlocked() async {
    if (!await storageFile.exists()) return <SmartPlaylistDefinition>[];
    try {
      final raw = await storageFile.readAsString();
      if (raw.trim().isEmpty) return <SmartPlaylistDefinition>[];
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <SmartPlaylistDefinition>[];
      final rawList = decoded['playlists'];
      if (rawList is! List) return <SmartPlaylistDefinition>[];
      return rawList
          .whereType<Map>()
          .map(
            (m) => SmartPlaylistDefinition.fromJson(m.cast<String, Object?>()),
          )
          .where((p) => p.id.isNotEmpty)
          .toList();
    } on FormatException {
      return <SmartPlaylistDefinition>[];
    } on FileSystemException {
      return <SmartPlaylistDefinition>[];
    }
  }

  Future<void> _writeUnlocked(List<SmartPlaylistDefinition> playlists) async {
    await storageFile.parent.create(recursive: true);
    final tmp = File('${storageFile.path}.tmp.$pid');
    final payload = const JsonEncoder.withIndent('  ')
        .convert(<String, Object?>{
          'schemaVersion': 1,
          'playlists': playlists.map((p) => p.toJson()).toList(growable: false),
        });
    await tmp.writeAsString(payload, flush: true);
    if (await storageFile.exists()) {
      await storageFile.delete();
    }
    await tmp.rename(storageFile.path);
  }
}

/// File-backed [ListeningHistoryStore] using [SerialWriteQueue] and bounded
/// retention so long-running desktop usage stays fast and crash-safe.
class FileListeningHistoryStore implements ListeningHistoryStore {
  final File storageFile;
  final int maxEvents;
  final SerialWriteQueue _writeQueue = SerialWriteQueue();

  FileListeningHistoryStore(this.storageFile, {this.maxEvents = 20000});

  @override
  Future<List<PlaySessionEvent>> loadEvents({DateTime? since}) async {
    await _writeQueue.idle;
    final events = await _readUnlocked();
    if (since == null) return events;
    final sinceUtc = since.toUtc();
    return events
        .where((e) => !e.playedAt.toUtc().isBefore(sinceUtc))
        .toList(growable: false);
  }

  @override
  Future<void> recordEvent(PlaySessionEvent event) {
    return _writeQueue.run(() async {
      final events = await _readUnlocked();
      events.add(event);
      final trimmed = events.length > maxEvents
          ? events.sublist(events.length - maxEvents)
          : events;
      await _writeUnlocked(trimmed);
    });
  }

  @override
  Future<void> clearHistory() {
    return _writeQueue.run(() async {
      await _writeUnlocked(const <PlaySessionEvent>[]);
    });
  }

  Future<List<PlaySessionEvent>> _readUnlocked() async {
    if (!await storageFile.exists()) return <PlaySessionEvent>[];
    try {
      final raw = await storageFile.readAsString();
      if (raw.trim().isEmpty) return <PlaySessionEvent>[];
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <PlaySessionEvent>[];
      final rawEvents = decoded['events'];
      if (rawEvents is! List) return <PlaySessionEvent>[];
      return rawEvents
          .whereType<Map>()
          .map((m) => PlaySessionEvent.fromJson(m.cast<String, Object?>()))
          .where((e) => e.sourcePath.isNotEmpty)
          .toList();
    } on FormatException {
      return <PlaySessionEvent>[];
    } on FileSystemException {
      return <PlaySessionEvent>[];
    }
  }

  Future<void> _writeUnlocked(List<PlaySessionEvent> events) async {
    await storageFile.parent.create(recursive: true);
    final tmp = File('${storageFile.path}.tmp.$pid');
    final payload = jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      'events': events.map((e) => e.toJson()).toList(growable: false),
    });
    await tmp.writeAsString(payload, flush: true);
    if (await storageFile.exists()) {
      await storageFile.delete();
    }
    await tmp.rename(storageFile.path);
  }
}
