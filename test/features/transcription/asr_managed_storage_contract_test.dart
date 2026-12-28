import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('all managed ASR writers use the shared root resolver', () async {
    final assembly = await File('lib/app/app_services.dart').readAsString();
    expect(
      assembly,
      contains('asrManagedStorageService = LocalAsrManagedStorageService()'),
    );
    expect(
      RegExp(
        r'managedRootResolver: asrManagedStorageService\.resolveRoot',
      ).allMatches(assembly).length,
      4,
    );

    for (final path in [
      'lib/features/transcription/data/services/managed_asr_runtime_manager.dart',
      'lib/features/transcription/data/services/managed_model_asr_runtime_manager.dart',
      'lib/features/transcription/data/services/resilient_asr_runtime_manager.dart',
    ]) {
      final source = await File(path).readAsString();
      expect(
        source,
        contains('Future<Directory> Function()? managedRootResolver'),
      );
    }
    for (final path in [
      'lib/features/transcription/data/services/managed_asr_runtime_paths.dart',
      'lib/features/transcription/data/services/managed_model_asr_runtime_manager.dart',
      'lib/features/transcription/data/services/resilient_asr_runtime_manager.dart',
    ]) {
      final source = await File(path).readAsString();
      expect(source, contains('final injected = managedRootResolver'));
    }
    final managedSource = await File(
      'lib/features/transcription/data/services/managed_asr_runtime_manager.dart',
    ).readAsString();
    expect(managedSource, contains('managedRootResolver: managedRootResolver'));
  });

  test('desktop setup and Settings expose safe managed storage relocation', () async {
    final setup = _setupSources();
    final settings = [
      await File(
        'lib/features/settings/presentation/widgets/ai_transcription_settings_section.dart',
      ).readAsString(),
      await File(
        'lib/features/settings/presentation/widgets/ai_transcription_settings_cards.dart',
      ).readAsString(),
      await File(
        'lib/features/settings/presentation/widgets/ai_transcription_settings_controller.dart',
      ).readAsString(),
    ].join('\n');
    final card = await File(
      'lib/features/transcription/presentation/widgets/asr_storage_preflight_card.dart',
    ).readAsString();
    final existingActions = await File(
      'lib/features/transcription/presentation/widgets/asr_existing_model_actions.dart',
    ).readAsString();

    expect(setup, contains('FilePicker.platform.getDirectoryPath'));
    expect(setup, contains('_managedStorageService.moveToParent(parent)'));
    expect(
      setup,
      contains('_managedStorageService.discoverAndAdoptExisting()'),
    );
    expect(setup, contains('_managedStorageService.adoptExistingAt(path)'));
    expect(setup, contains('showAsrExistingModelPathDialog(context)'));
    expect(setup, contains('AsrExistingModelCard'));
    expect(setup, contains('onChangeLocation:'));
    expect(setup, contains('AsrFolderText.pickExistingTitle'));
    expect(setup, contains('AsrFolderText.notFound'));
    expect(setup, contains('result.adoptedExisting'));
    expect(setup, contains('此步骤不会下载'));

    expect(settings, contains('FilePicker.platform.getDirectoryPath'));
    expect(settings, contains('_managedStorageService.moveToParent('));
    expect(settings, contains('_managedStorageService.moveToDefault('));
    expect(
      settings,
      contains('_managedStorageService.discoverAndAdoptExisting()'),
    );
    expect(settings, contains('_managedStorageService.adoptExistingAt(path)'));
    expect(settings, contains('showAsrExistingModelPathDialog(context)'));
    expect(settings, contains('AsrExistingModelCard'));
    expect(settings, contains('正在迁移'));
    expect(settings, contains('AsrFolderText.pickExistingTitle'));
    expect(settings, contains('AsrFolderText.moveConfirmation('));
    expect(settings, contains('result.adoptedExisting'));
    expect(settings, contains('if (repaired.isConfigured)'));
    expect(settings, contains('_settingsStore.save(repaired)'));
    expect(settings, contains('Icons.folder_open_rounded'));
    expect(settings, contains('校验并补齐缺失组件'));

    expect(existingActions, contains('一键识别已有模型'));
    expect(existingActions, contains('粘贴路径识别'));
    expect(existingActions, contains('AsrFolderText.cardMessage'));
    expect(existingActions, contains('showAsrExistingModelPathDialog'));

    expect(card, contains('VoidCallback? onChangeLocation'));
    expect(card, contains('换一个磁盘 / 文件夹'));
    expect(card, contains('Icons.folder_open_rounded'));
    expect(card, isNot(contains('drive_file_move_outline_rounded')));
  });

  test(
    'migration is copy-first and validates before switching the root',
    () async {
      final source = await File(
        'lib/features/transcription/data/services/local_asr_managed_storage_service.dart',
      ).readAsString();

      final copy = source.indexOf('await _copyTree(');
      final verify = source.indexOf(
        'copiedStats.files != sourceStats.files',
        copy,
      );
      final promote = source.indexOf(
        'await staging.rename(target.path)',
        verify,
      );
      final persist = source.indexOf('await _writeConfiguredRoot(', promote);
      final deleteOld = source.indexOf(
        'await source.delete(recursive: true)',
        persist,
      );

      expect(copy, greaterThanOrEqualTo(0));
      expect(verify, greaterThan(copy));
      expect(promote, greaterThan(verify));
      expect(persist, greaterThan(promote));
      expect(deleteOld, greaterThan(persist));
      expect(source, contains(".ASRRuntime.migrating-"));
      expect(source, contains('目标位置已经存在 LyricForge ASRRuntime 数据'));
      expect(source, contains('_pathsOverlap(source.path, target.path)'));
      expect(source, contains('目标位置不能位于当前 ASRRuntime 目录内部'));
      expect(source, contains('_resolveSelectionTarget'));
      expect(source, contains('_looksLikeManagedAsrRoot'));
      expect(source, contains('_findExistingRoots'));
      expect(source, contains('_unwrapRepeatedManagedRoot'));
      expect(source, contains('.runtime-health-v1.json'));
      expect(source, contains('discoverAndAdoptExisting'));
      expect(source, contains('adoptExistingAt'));
      expect(source, contains('adoptedExisting: true'));
      final adoption = source.indexOf('if (targetIsExistingRoot)');
      final overlap = source.indexOf(
        '_pathsOverlap(source.path, target.path)',
        adoption,
      );
      expect(adoption, greaterThanOrEqualTo(0));
      expect(overlap, greaterThan(adoption));
    },
  );
}

/// The first-run setup dialog, its cards, controller and wording (audit I-03
/// split the 957-line dialog into these files).
String _setupSources() =>
    [
          'asr_runtime_setup_dialog.dart',
          'asr_runtime_setup_cards.dart',
          'asr_runtime_setup_controller.dart',
          'asr_runtime_setup_text.dart',
        ]
        .map(
          (name) => File(
            'lib/features/transcription/presentation/widgets/$name',
          ).readAsStringSync(),
        )
        .join('\n');
