import '../models/shared_project_package.dart';
import '../models/shared_project_summary.dart';

/// Builds the KTV project list a Media Hub session can transfer (Slice F of
/// the Media Hub plan). Unlike the track catalog — snapshotted when sharing
/// starts — project listings are read live per request, so projects saved
/// while sharing stays on are immediately visible to the client.
abstract class ProjectShareCatalog {
  Future<List<SharedProjectSummary>> listProjects();

  /// The transferable package of [id], or null when the project is gone or
  /// has no readable component at all.
  Future<SharedProjectPackage?> packageFor(String id);
}
