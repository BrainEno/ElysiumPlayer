import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/models/reference_lyric_line.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/lyric_alignment_service.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_slot_replacement_resolver.dart';
import 'package:lyric_forge_ktv/features/lyrics/domain/services/reference_timeline_completion_service.dart';
import 'package:lyric_forge_ktv/features/project/domain/models/lyric_document.dart';

void main() {
  const aligner = LyricAlignmentService();
  const completionService = ReferenceTimelineCompletionService();
  const resolver = ReferenceSlotReplacementResolver();

  LyricLine line(
    String id,
    String text,
    int startMs,
    int endMs, {
    int confidence = 70,
  }) => LyricLine(
    id: id,
    text: text,
    startTime: Duration(milliseconds: startMs),
    endTime: Duration(milliseconds: endMs),
    confidence: confidence,
  );

  ReferenceLyricLine ref(String text, {int? startMs, int? endMs}) =>
      ReferenceLyricLine(
        text: text,
        startTime: startMs == null ? null : Duration(milliseconds: startMs),
        endTime: endMs == null ? null : Duration(milliseconds: endMs),
      );

  test(
    'timed reference overlapping wrong ASR line becomes replace, not insert',
    () {
      final draft = LyricDocument(
        language: 'en',
        lines: [
          line('l1', 'She rode to the devil and asked him to pay', 7000, 15000),
          line('l2', 'She grew to see', 16000, 20000),
          line(
            'l3',
            'She gathered together some shells for her head',
            21000,
            29000,
          ),
        ],
      );
      final refs = [
        ref(
          'She rode to the devil and asked him to pay',
          startMs: 7000,
          endMs: 15000,
        ),
        ref('She rode to the sea', startMs: 16200, endMs: 19800),
        ref(
          'She gathered together some shells for her head',
          startMs: 21000,
          endMs: 29000,
        ),
      ];
      final alignment = aligner.align(document: draft, referenceLines: refs);
      final completion = completionService.buildPlan(
        document: draft,
        alignment: alignment,
      );
      final resolution = resolver.resolve(
        draft: draft,
        alignment: alignment,
        completionPlan: completion,
      );

      expect(resolution.actions, hasLength(1));
      final action = resolution.actions.first;
      expect(action.kind, ReferenceSlotActionKind.replace);
      expect(action.asrLineIndices, [1]);
      expect(action.referenceIndices, [1]);
      expect(action.replacementTexts, ['She rode to the sea']);
      expect(resolution.consumedReferenceIndices, {1});

      final applied = resolver.applySlotActions(
        document: draft,
        actions: [action],
      );
      expect(applied.lines, hasLength(3));
      expect(applied.lines[1].text, 'She rode to the sea');
      expect(applied.lines[1].startTime, const Duration(milliseconds: 16000));
      expect(applied.lines[1].endTime, const Duration(milliseconds: 20000));
      expect(applied.lines[1].id, 'l2');
    },
  );

  test(
    'merged ASR row matching two contiguous reference lines uses splitReplace',
    () {
      final draft = LyricDocument(
        language: 'en',
        lines: [
          line('l1', 'My wild love went riding she rode all the day', 0, 8000),
          line('l2', 'She rode to the devil', 9000, 14000),
        ],
      );
      final refs = [
        ref('My wild love went riding', startMs: 0, endMs: 4000),
        ref('she rode all the day', startMs: 4000, endMs: 8000),
        ref('She rode to the devil', startMs: 9000, endMs: 14000),
      ];
      final alignment = aligner.align(document: draft, referenceLines: refs);
      final completion = completionService.buildPlan(
        document: draft,
        alignment: alignment,
      );
      final resolution = resolver.resolve(
        draft: draft,
        alignment: alignment,
        completionPlan: completion,
      );

      expect(resolution.actions, hasLength(1));
      final action = resolution.actions.first;
      expect(action.kind, ReferenceSlotActionKind.splitReplace);
      expect(action.asrLineIndices, [0]);
      expect(action.referenceIndices, [0, 1]);
      expect(action.safeForAutoApply, isTrue);

      final applied = resolver.applySlotActions(
        document: draft,
        actions: [action],
      );
      expect(applied.lines, hasLength(3));
      expect(applied.lines[0].text, 'My wild love went riding');
      expect(applied.lines[1].text, 'she rode all the day');
      expect(applied.lines[0].startTime, Duration.zero);
      expect(applied.lines[0].endTime, applied.lines[1].startTime);
      expect(applied.lines[1].endTime, const Duration(milliseconds: 8000));
      expect(applied.lines[0].endTime, greaterThan(applied.lines[0].startTime));
    },
  );

  test('split ASR fragments matching one reference line use mergeReplace', () {
    final draft = LyricDocument(
      language: 'en',
      lines: [
        line('l1', 'My wild love went riding', 0, 3000),
        line('l2', 'she rode all the day', 3100, 6000),
        line('l3', 'She rode to the devil', 7000, 12000),
      ],
    );
    final refs = [
      ref(
        'My wild love went riding she rode all the day',
        startMs: 0,
        endMs: 6000,
      ),
      ref('She rode to the devil', startMs: 7000, endMs: 12000),
    ];
    final alignment = aligner.align(document: draft, referenceLines: refs);
    final completion = completionService.buildPlan(
      document: draft,
      alignment: alignment,
    );
    final resolution = resolver.resolve(
      draft: draft,
      alignment: alignment,
      completionPlan: completion,
    );

    expect(resolution.actions, hasLength(1));
    final action = resolution.actions.first;
    expect(action.kind, ReferenceSlotActionKind.mergeReplace);
    expect(action.asrLineIndices, [0, 1]);
    expect(action.referenceIndices, [0]);
    expect(action.safeForAutoApply, isTrue);

    final applied = resolver.applySlotActions(
      document: draft,
      actions: [action],
    );
    expect(applied.lines, hasLength(2));
    expect(
      applied.lines[0].text,
      'My wild love went riding she rode all the day',
    );
    expect(applied.lines[0].startTime, Duration.zero);
    expect(applied.lines[0].endTime, const Duration(milliseconds: 6000));
    expect(applied.lines[0].id, 'l1');
  });

  test('untimed exact 1:1 gap slot replaces in place', () {
    final draft = LyricDocument(
      language: 'zh',
      lines: [
        line('l1', '窗外的雨停了又下', 1000, 4000),
        line('l2', '晚风轻轻的吹吧', 5000, 8000),
        line('l3', '我还在等你的回答', 9000, 12000),
      ],
    );
    final refs = [ref('窗外的雨停了又下'), ref('晚风轻轻吹过来'), ref('我还在等你的回答')];
    final alignment = aligner.align(document: draft, referenceLines: refs);
    final completion = completionService.buildPlan(
      document: draft,
      alignment: alignment,
    );
    final resolution = resolver.resolve(
      draft: draft,
      alignment: alignment,
      completionPlan: completion,
    );

    expect(resolution.actions, hasLength(1));
    final action = resolution.actions.first;
    expect(action.kind, ReferenceSlotActionKind.replace);
    expect(action.asrLineIndices, [1]);
    expect(action.referenceIndices, [1]);
    expect(action.safeForAutoApply, isTrue);
  });

  test('protected manual lines are never replaced by slot actions', () {
    final draft = LyricDocument(
      language: 'en',
      lines: [
        line('l1', 'My wild love went riding she rode all the day', 0, 8000),
        line('l2', 'She rode to the devil', 9000, 14000),
      ],
    );
    final refs = [
      ref('My wild love went riding', startMs: 0, endMs: 4000),
      ref('she rode all the day', startMs: 4000, endMs: 8000),
      ref('She rode to the devil', startMs: 9000, endMs: 14000),
    ];
    final alignment = aligner.align(document: draft, referenceLines: refs);
    final completion = completionService.buildPlan(
      document: draft,
      alignment: alignment,
    );
    final resolution = resolver.resolve(
      draft: draft,
      alignment: alignment,
      completionPlan: completion,
      protectedLineIndices: const {0},
    );

    expect(resolution.actions, isEmpty);
    expect(resolution.conflictingMissingReferenceIndices, isNotEmpty);
  });

  test('overlapping unresolved missing ref is marked conflicting', () {
    final draft = LyricDocument(
      language: 'en',
      lines: [
        line('l1', 'Line one exact match', 0, 5000),
        line('l2', 'Completely unrelated vocal jam', 5000, 10000),
        line('l3', 'Line three exact match', 10000, 15000),
      ],
    );
    final refs = [
      ref('Line one exact match', startMs: 0, endMs: 5000),
      ref('Completely unrelated vocal jam', startMs: 5000, endMs: 10000),
      ref('Some totally new lyric line', startMs: 6000, endMs: 9000),
      ref('Line three exact match', startMs: 10000, endMs: 15000),
    ];
    final alignment = aligner.align(document: draft, referenceLines: refs);
    final completion = completionService.buildPlan(
      document: draft,
      alignment: alignment,
    );
    final resolution = resolver.resolve(
      draft: draft,
      alignment: alignment,
      completionPlan: completion,
    );

    expect(resolution.conflictingMissingReferenceIndices, contains(2));
  });

  test(
    'truncated merged ASR line (Riders On The Storm line 2) uses splitReplace without pulling R1..R3',
    () {
      final draft = LyricDocument(
        language: 'en',
        lines: [
          line('l1', 'Riders on the Storm', 0, 13120),
          line(
            'l2',
            'Without a phone and hacked her out on loan',
            30000,
            33900,
          ),
          line('l3', 'Riders on the storm', 33900, 36340),
        ],
      );
      final refs = [
        ref('Riders on the storm'),
        ref('Riders on the storm'),
        ref('Into this house we\'re born'),
        ref('Into this world we\'re thrown'),
        ref('Like a dog without a bone'),
        ref('An actor out on loan'),
        ref('Riders on the storm'),
      ];
      final alignment = aligner.align(document: draft, referenceLines: refs);
      final completion = completionService.buildPlan(
        document: draft,
        alignment: alignment,
      );
      final resolution = resolver.resolve(
        draft: draft,
        alignment: alignment,
        completionPlan: completion,
      );

      final splitActions = resolution.actions
          .where((a) => a.kind == ReferenceSlotActionKind.splitReplace)
          .toList();
      expect(splitActions, hasLength(1));
      final action = splitActions.first;
      expect(action.asrLineIndices, [1]);
      expect(action.referenceIndices, [4, 5]);
      expect(action.replacementTexts, [
        'Like a dog without a bone',
        'An actor out on loan',
      ]);
      expect(action.safeForAutoApply, isTrue);

      final applied = resolver.applySlotActions(
        document: draft,
        actions: [action],
      );
      expect(applied.lines.map((l) => l.text).toList(), [
        'Riders on the Storm',
        'Like a dog without a bone',
        'An actor out on loan',
        'Riders on the storm',
      ]);
      expect(applied.lines[1].startTime, const Duration(milliseconds: 30000));
      expect(applied.lines[2].endTime, const Duration(milliseconds: 33900));
      expect(applied.lines[1].confidence, lessThan(100));
      expect(applied.lines[1].confidence, greaterThanOrEqualTo(55));
    },
  );

  test(
    'single-line match in a multi-ref gap does not trigger false splitReplace',
    () {
      final draft = LyricDocument(
        language: 'en',
        lines: [
          line('l1', 'Into this world we\'re thrown', 20000, 25000),
          line('l2', 'And packed her out on loan', 30000, 34000),
          line('l3', 'Riders on the storm', 34000, 38000),
        ],
      );
      final refs = [
        ref('Into this world we\'re thrown'),
        ref('Extra intro line here'),
        ref('Like a dog without a bone'),
        ref('An actor out on loan'),
        ref('Riders on the storm'),
      ];
      final alignment = aligner.align(document: draft, referenceLines: refs);
      final completion = completionService.buildPlan(
        document: draft,
        alignment: alignment,
      );
      final resolution = resolver.resolve(
        draft: draft,
        alignment: alignment,
        completionPlan: completion,
      );

      expect(
        resolution.actions.where(
          (a) => a.kind == ReferenceSlotActionKind.splitReplace,
        ),
        isEmpty,
      );
      expect(resolution.actions, hasLength(1));
      expect(resolution.actions.first.kind, ReferenceSlotActionKind.replace);
      expect(resolution.actions.first.referenceIndices, [3]);
      expect(resolution.actions.first.replacementTexts, [
        'An actor out on loan',
      ]);
    },
  );

  test(
    'long mega-merged ASR row spanning 6 reference lines auto-splits safely',
    () {
      final draft = LyricDocument(
        language: 'en',
        lines: [
          line('l1', 'Ashen lady', 141000, 145000),
          line(
            'l2',
            'Give up your vows, give up your vows, to save our city, to save our city, right now, when I walk out of my mind, I\'ve got myself a fear.',
            146620,
            171640,
          ),
          line('l3', 'Let it roll', 190000, 193000),
        ],
      );
      final refs = [
        ref('Ashen lady'),
        ref('Give up your vows'),
        ref('Give up your vows'),
        ref('Save our city'),
        ref('Save our city'),
        ref('Right now'),
        ref('Well, I woke up this morning and I got myself a beer'),
        ref('Let it roll'),
      ];
      final alignment = aligner.align(document: draft, referenceLines: refs);
      final completion = completionService.buildPlan(
        document: draft,
        alignment: alignment,
      );
      final resolution = resolver.resolve(
        draft: draft,
        alignment: alignment,
        completionPlan: completion,
      );

      final splits = resolution.actions
          .where((a) => a.kind == ReferenceSlotActionKind.splitReplace)
          .toList();
      expect(splits, hasLength(1));
      expect(splits.first.referenceIndices, [1, 2, 3, 4, 5, 6]);
      expect(splits.first.safeForAutoApply, isTrue);
    },
  );

  test(
    'identical repeated chorus lines in unequal gap do not block each other',
    () {
      final draft = LyricDocument(
        language: 'en',
        lines: [
          line('l1', 'A good time', 38000, 41000),
          line('l2', 'Let it go baby go', 67000, 72000),
          line('l3', 'All night long', 82000, 86000),
        ],
      );
      final refs = [
        ref('A good time'),
        ref('Let it roll, baby, roll'),
        ref('Let it roll, baby, roll'),
        ref('Let it roll, baby, roll'),
        ref('All night long'),
      ];
      final alignment = aligner.align(document: draft, referenceLines: refs);
      final completion = completionService.buildPlan(
        document: draft,
        alignment: alignment,
      );
      final resolution = resolver.resolve(
        draft: draft,
        alignment: alignment,
        completionPlan: completion,
      );

      expect(resolution.actions, hasLength(1));
      expect(resolution.actions.first.kind, ReferenceSlotActionKind.replace);
      expect(resolution.actions.first.replacementTexts, [
        'Let it roll, baby, roll',
      ]);
      expect(resolution.actions.first.reason, 'gap-unambiguous-replace');
    },
  );
}
