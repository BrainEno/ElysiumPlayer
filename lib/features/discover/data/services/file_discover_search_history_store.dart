import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../domain/models/open_audio_models.dart';
import '../../domain/services/discover_search_history_store.dart';

class FileDiscoverSearchHistoryStore implements DiscoverSearchHistoryStore {
  static const int maxHistoryEntries = 25;
  static const int maxSavedEntries = 50;

  final Future<File> Function()? _fileResolver;

  FileDiscoverSearchHistoryStore({Future<File> Function()? fileResolver})
    : _fileResolver = fileResolver;

  Future<File> _resolveFile() async {
    if (_fileResolver != null) return _fileResolver();
    final support = await getApplicationSupportDirectory();
    await support.create(recursive: true);
    return File(
      '${support.path}${Platform.pathSeparator}discover_search_history.json',
    );
  }

  Future<Map<String, dynamic>> _readStore() async {
    try {
      final file = await _resolveFile();
      if (!await file.exists()) return <String, dynamic>{};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
      return <String, dynamic>{};
    } catch (_) {
      // Corrupt or unreadable history file falls back to empty state without
      // blocking discovery.
      return <String, dynamic>{};
    }
  }

  Future<void> _writeStore(Map<String, dynamic> data) async {
    final file = await _resolveFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(data), flush: true);
  }

  @override
  Future<List<String>> loadHistory() async {
    final store = await _readStore();
    final raw = store['history'];
    if (raw is! List) return const <String>[];
    return raw
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .take(maxHistoryEntries)
        .toList(growable: false);
  }

  @override
  Future<List<String>> recordQuery(String query) async {
    final trimmed = query.trim();
    final store = await _readStore();
    final current = await loadHistory();
    if (trimmed.isEmpty) return current;
    final next = <String>[
      trimmed,
      for (final item in current)
        if (item.toLowerCase() != trimmed.toLowerCase()) item,
    ].take(maxHistoryEntries).toList(growable: false);
    store['history'] = next;
    await _writeStore(store);
    return next;
  }

  @override
  Future<void> clearHistory() async {
    final store = await _readStore();
    store['history'] = const <String>[];
    await _writeStore(store);
  }

  @override
  Future<List<SavedSearchEntry>> loadSavedSearches() async {
    final store = await _readStore();
    final raw = store['saved'];
    if (raw is! List) return const <SavedSearchEntry>[];
    final entries = <SavedSearchEntry>[];
    for (final item in raw) {
      if (item is Map) {
        final parsed = SavedSearchEntry.fromJson(
          Map<String, dynamic>.from(item),
        );
        if (parsed.id.isNotEmpty) entries.add(parsed);
      }
    }
    return List<SavedSearchEntry>.unmodifiable(entries);
  }

  @override
  Future<List<SavedSearchEntry>> saveSearch(SavedSearchEntry entry) async {
    final store = await _readStore();
    final existing = await loadSavedSearches();
    final next = <SavedSearchEntry>[
      entry,
      for (final item in existing)
        if (item.id != entry.id) item,
    ].take(maxSavedEntries).toList(growable: false);
    store['saved'] = next.map((e) => e.toJson()).toList(growable: false);
    await _writeStore(store);
    return next;
  }

  @override
  Future<List<SavedSearchEntry>> removeSavedSearch(String id) async {
    final store = await _readStore();
    final existing = await loadSavedSearches();
    final next = existing
        .where((item) => item.id != id)
        .toList(growable: false);
    store['saved'] = next.map((e) => e.toJson()).toList(growable: false);
    await _writeStore(store);
    return next;
  }
}
