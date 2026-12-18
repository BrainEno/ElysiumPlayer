import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/file_proofread_outcome_journal.dart';
import 'package:lyric_forge_ktv/features/lyrics/data/services/file_source_health_store.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/online_lyric_candidate.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/online/source_health.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/auto_proofread_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/proofreading/proofread_outcome_journal.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('proofread_journal');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<Directory> support() async => tempDir;

  ProofreadRunRecord record(int minute, {int corrected = 2}) {
    return ProofreadRunRecord(
      at: DateTime.utc(2026, 12, 9, 12, minute),
      landing: ProofreadRunLanding.applied,
      status: AutoProofreadLyricStatus.applied,
      correctedLines: corrected,
      insertedLines: 1,
      bestDraftCoverage: 0.8,
      failedSources: const ['netease'],
    );
  }

  group('FileProofreadOutcomeJournal', () {
    test('round-trips records newest first', () async {
      final journal = FileProofreadOutcomeJournal(directory: support);
      await journal.record(record(1, corrected: 3));
      await journal.record(record(2, corrected: 5));

      final loaded = await journal.loadRecent();
      expect(loaded, hasLength(2));
      expect(loaded.first.at, DateTime.utc(2026, 12, 9, 12, 2));
      expect(loaded.first.correctedLines, 5);
      expect(loaded.first.failedSources, ['netease']);
    });

    test('keeps only the newest records past capacity', () async {
      final journal = FileProofreadOutcomeJournal(
        directory: support,
        capacity: 3,
      );
      for (var minute = 1; minute <= 5; minute++) {
        await journal.record(record(minute));
      }
      final loaded = await journal.loadRecent();
      expect(loaded, hasLength(3));
      expect(loaded.first.at, DateTime.utc(2026, 12, 9, 12, 5));
      expect(loaded.last.at, DateTime.utc(2026, 12, 9, 12, 3));
    });

    test('a corrupt file reads empty and the next record self-heals', () async {
      final journal = FileProofreadOutcomeJournal(directory: support);
      final file = File('${tempDir.path}/proofread_outcomes.json');
      await file.writeAsString('not json at all');

      expect(await journal.loadRecent(), isEmpty);
      await journal.record(record(9));
      final healed = await journal.loadRecent();
      expect(healed, hasLength(1));
      expect(healed.single.correctedLines, 2);
    });

    test('rows that are not landing records are skipped, not fatal', () async {
      final journal = FileProofreadOutcomeJournal(directory: support);
      final file = File('${tempDir.path}/proofread_outcomes.json');
      await file.writeAsString(
        jsonEncode({
          'version': 1,
          'records': [
            {'kindOf': 'lyrics'},
            record(4).toJson(),
          ],
        }),
      );
      final loaded = await journal.loadRecent();
      expect(loaded, hasLength(1));
      expect(loaded.single.at, DateTime.utc(2026, 12, 9, 12, 4));
    });

    test('statusless landings survive the round-trip', () async {
      final journal = FileProofreadOutcomeJournal(directory: support);
      await journal.record(
        ProofreadRunRecord(
          at: DateTime.utc(2026, 12, 9, 13),
          landing: ProofreadRunLanding.error,
          status: null,
        ),
      );
      final loaded = await journal.loadRecent();
      expect(loaded.single.landing, ProofreadRunLanding.error);
      expect(loaded.single.status, isNull);
    });
  });

  group('FileSourceHealthStore', () {
    test('round-trips snapshots and trims to capacity', () async {
      final store = FileSourceHealthStore(directory: support, capacity: 2);
      for (var hour = 1; hour <= 4; hour++) {
        await store.add(
          SourceHealthSnapshot(
            checkedAtUtc: DateTime.utc(2026, 12, 9, hour),
            results: const [
              SourceProbeResult(
                kind: OnlineLyricSourceKind.lrclib,
                ok: true,
                latency: Duration(milliseconds: 90),
                candidateCount: 2,
              ),
            ],
          ),
        );
      }
      final loaded = await store.loadSnapshots();
      expect(loaded, hasLength(2));
      expect(loaded.first.checkedAtUtc, DateTime.utc(2026, 12, 9, 4));
    });

    test('a corrupt file reads empty', () async {
      final store = FileSourceHealthStore(directory: support);
      await File('${tempDir.path}/source_health.json').writeAsString('[');
      expect(await store.loadSnapshots(), isEmpty);
    });
  });

  group('ProofreadOutcomeStats', () {
    test('sums counts and splits landings and statuses', () {
      final stats = ProofreadOutcomeStats.fromRecords([
        record(1, corrected: 3),
        record(2, corrected: 7),
        ProofreadRunRecord(
          at: DateTime.utc(2026, 12, 9, 12, 3),
          landing: ProofreadRunLanding.cancelled,
          status: AutoProofreadLyricStatus.noMatch,
          uncertainLines: 4,
          greyAccepted: 2,
          greyDropped: 1,
          failedSources: const ['kugou', 'netease'],
        ),
      ]);
      expect(stats.totalRuns, 3);
      expect(stats.correctedLines, 10);
      expect(stats.landings[ProofreadRunLanding.applied], 2);
      expect(stats.landings[ProofreadRunLanding.cancelled], 1);
      expect(stats.statuses[AutoProofreadLyricStatus.applied], 2);
      expect(stats.statuses[AutoProofreadLyricStatus.noMatch], 1);
      expect(stats.uncertainLines, 4);
      expect(stats.greyAccepted, 2);
      expect(stats.greyDropped, 1);
      expect(stats.runsWithSourceFailures, 3);
    });

    test('an empty history is all zeroes', () {
      final stats = ProofreadOutcomeStats.fromRecords(const []);
      expect(stats.totalRuns, 0);
      expect(stats.correctedLines, 0);
    });
  });

  group('ProofreadRunRecord parsing', () {
    test('rejects rows that are not landing records', () {
      ProofreadRunRecord? parse(Object? json) =>
          ProofreadRunRecord.tryParse(json);
      expect(parse(<String, Object?>{}), isNull);
      expect(parse('a string'), isNull);
      expect(
        parse({'at': 'not-a-date', 'landing': 'applied', 'status': 'applied'}),
        isNull,
      );
      expect(
        parse({
          'at': DateTime.utc(2026).toIso8601String(),
          'landing': 'lyrics',
          'status': 'applied',
        }),
        isNull,
      );
      expect(
        parse({
          'at': DateTime.utc(2026).toIso8601String(),
          'landing': 'applied',
          'status': 'applied',
          'correctedLines': 'many',
        }),
        isNull,
      );
    });
  });
}
