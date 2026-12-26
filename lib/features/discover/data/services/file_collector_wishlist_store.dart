import 'dart:convert';
import 'dart:io';

import 'package:charset/charset.dart';

import '../../domain/models/collector_wishlist_models.dart';
import '../../domain/services/collector_wishlist_parser.dart';
import '../../domain/services/collector_wishlist_store.dart';

/// File-backed JSON implementation of [CollectorWishlistStore].
class FileCollectorWishlistStore implements CollectorWishlistStore {
  final Future<String> Function() _filePathResolver;

  FileCollectorWishlistStore({
    required Future<String> Function() filePathResolver,
  }) : _filePathResolver = filePathResolver;

  @override
  Future<List<CollectorWishlistItem>> loadItems() async {
    final file = File(await _filePathResolver());
    if (!await file.exists()) {
      return const <CollectorWishlistItem>[];
    }
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <CollectorWishlistItem>[];
      }
      return decoded
          .whereType<Map<String, Object?>>()
          .map(CollectorWishlistItem.fromJson)
          .where((item) => item.id.isNotEmpty && item.title.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const <CollectorWishlistItem>[];
    }
  }

  @override
  Future<CollectorWishlistParseResult> importText(
    String rawText, {
    String? sourceName,
  }) async {
    final parsed = CollectorWishlistParser.parseAuto(
      rawText,
      fileName: sourceName,
    );
    if (parsed.items.isEmpty) {
      return parsed;
    }
    await _mergeAndSave(parsed.items);
    return parsed;
  }

  @override
  Future<CollectorWishlistParseResult> importFile(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw FileSystemException('清单文件不存在', filePath);
    }
    final bytes = await file.readAsBytes();
    final content = _decodeTextBytes(bytes);
    final normalized = filePath.replaceAll('\\', '/');
    final fileName = normalized.split('/').last;
    return importText(content, sourceName: fileName);
  }

  @override
  Future<void> removeItem(String id) async {
    final current = await loadItems();
    final next = current.where((item) => item.id != id).toList(growable: false);
    await _save(next);
  }

  @override
  Future<void> clear() async {
    await _save(const <CollectorWishlistItem>[]);
  }

  Future<void> _mergeAndSave(List<CollectorWishlistItem> incoming) async {
    final existing = await loadItems();
    final byId = <String, CollectorWishlistItem>{
      for (final item in existing) item.id: item,
    };
    for (final item in incoming) {
      byId.putIfAbsent(item.id, () => item);
    }
    await _save(byId.values.toList(growable: false));
  }

  Future<void> _save(List<CollectorWishlistItem> items) async {
    final path = await _filePathResolver();
    final file = File(path);
    await file.parent.create(recursive: true);
    final tmp = File('$path.tmp');
    final encoded = jsonEncode(
      items.map((item) => item.toJson()).toList(growable: false),
    );
    await tmp.writeAsString(encoded, flush: true);
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(path);
  }

  static String _decodeTextBytes(List<int> bytes) {
    try {
      return utf8.decode(bytes);
    } catch (_) {
      try {
        return gbk.decode(bytes);
      } catch (_) {
        try {
          return shiftJis.decode(bytes);
        } catch (_) {
          return latin1.decode(bytes);
        }
      }
    }
  }
}
