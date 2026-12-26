import '../models/open_audio_models.dart';

/// Local persistence for discovery search history and user-saved search
/// presets/conditions.
abstract class DiscoverSearchHistoryStore {
  Future<List<String>> loadHistory();
  Future<List<String>> recordQuery(String query);
  Future<void> clearHistory();

  Future<List<SavedSearchEntry>> loadSavedSearches();
  Future<List<SavedSearchEntry>> saveSearch(SavedSearchEntry entry);
  Future<List<SavedSearchEntry>> removeSavedSearch(String id);
}
