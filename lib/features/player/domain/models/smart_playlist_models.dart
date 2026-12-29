/// Domain models for rule-driven Smart Playlists (dynamic collector views).
///
/// Pure Dart value objects with full JSON serialization and built-in presets
/// tailored for lossless & underground/experimental music collectors.
enum SmartPlaylistField {
  title,
  artist,
  album,
  genre,
  format,
  year,
  durationSeconds,
  fileSizeBytes,
  sourcePath,
  playCount,
  skipCount,
  daysSinceAdded,
  daysSinceLastPlayed,
  isLossless,
  hasArtwork,
  isMissing,
}

enum SmartPlaylistOperator {
  equals,
  notEquals,
  contains,
  notContains,
  startsWith,
  matchesRegex,
  greaterThan,
  greaterOrEqual,
  lessThan,
  lessOrEqual,
  inList,
  isTrue,
  isFalse,
  isEmpty,
  isNotEmpty,
}

enum SmartPlaylistCombinator { all, any, none }

enum SmartPlaylistSortField {
  addedAt,
  lastPlayedAt,
  playCount,
  title,
  artist,
  year,
  durationMs,
  fileSizeBytes,
  randomSeeded,
}

class SmartPlaylistCondition {
  final SmartPlaylistField field;
  final SmartPlaylistOperator operator;
  final String? stringValue;
  final num? numberValue;
  final List<String> listValues;

  SmartPlaylistCondition({
    required this.field,
    required this.operator,
    this.stringValue,
    this.numberValue,
    List<String> listValues = const <String>[],
  }) : listValues = List<String>.unmodifiable(listValues);

  Map<String, Object?> toJson() => <String, Object?>{
    'field': field.name,
    'operator': operator.name,
    if (stringValue != null) 'stringValue': stringValue,
    if (numberValue != null) 'numberValue': numberValue,
    if (listValues.isNotEmpty) 'listValues': listValues,
  };

  factory SmartPlaylistCondition.fromJson(Map<String, Object?> json) {
    final field = SmartPlaylistField.values.firstWhere(
      (f) => f.name == '${json['field'] ?? ''}',
      orElse: () => SmartPlaylistField.title,
    );
    final op = SmartPlaylistOperator.values.firstWhere(
      (o) => o.name == '${json['operator'] ?? ''}',
      orElse: () => SmartPlaylistOperator.contains,
    );
    final rawList = json['listValues'];
    return SmartPlaylistCondition(
      field: field,
      operator: op,
      stringValue: json['stringValue'] as String?,
      numberValue: json['numberValue'] as num?,
      listValues: rawList is List
          ? rawList.whereType<String>().toList(growable: false)
          : const <String>[],
    );
  }
}

class SmartPlaylistRuleGroup {
  final SmartPlaylistCombinator combinator;
  final List<SmartPlaylistCondition> conditions;
  final List<SmartPlaylistRuleGroup> subgroups;

  SmartPlaylistRuleGroup({
    this.combinator = SmartPlaylistCombinator.all,
    List<SmartPlaylistCondition> conditions = const <SmartPlaylistCondition>[],
    List<SmartPlaylistRuleGroup> subgroups = const <SmartPlaylistRuleGroup>[],
  }) : conditions = List<SmartPlaylistCondition>.unmodifiable(conditions),
       subgroups = List<SmartPlaylistRuleGroup>.unmodifiable(subgroups);

  bool get isEmpty => conditions.isEmpty && subgroups.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'combinator': combinator.name,
    'conditions': conditions.map((c) => c.toJson()).toList(growable: false),
    'subgroups': subgroups.map((g) => g.toJson()).toList(growable: false),
  };

  factory SmartPlaylistRuleGroup.fromJson(Map<String, Object?> json) {
    final comb = SmartPlaylistCombinator.values.firstWhere(
      (c) => c.name == '${json['combinator'] ?? ''}',
      orElse: () => SmartPlaylistCombinator.all,
    );
    final rawConds = json['conditions'];
    final rawGroups = json['subgroups'];
    return SmartPlaylistRuleGroup(
      combinator: comb,
      conditions: rawConds is List
          ? rawConds
                .whereType<Map>()
                .map(
                  (m) => SmartPlaylistCondition.fromJson(
                    m.cast<String, Object?>(),
                  ),
                )
                .toList(growable: false)
          : const <SmartPlaylistCondition>[],
      subgroups: rawGroups is List
          ? rawGroups
                .whereType<Map>()
                .map(
                  (m) => SmartPlaylistRuleGroup.fromJson(
                    m.cast<String, Object?>(),
                  ),
                )
                .toList(growable: false)
          : const <SmartPlaylistRuleGroup>[],
    );
  }
}

class SmartPlaylistDefinition {
  final String id;
  final String name;
  final String description;
  final SmartPlaylistRuleGroup rootGroup;
  final SmartPlaylistSortField sortBy;
  final bool descending;
  final int? limit;
  final bool isBuiltIn;
  final DateTime createdAt;
  final DateTime updatedAt;

  const SmartPlaylistDefinition({
    required this.id,
    required this.name,
    this.description = '',
    required this.rootGroup,
    this.sortBy = SmartPlaylistSortField.addedAt,
    this.descending = true,
    this.limit,
    this.isBuiltIn = false,
    required this.createdAt,
    required this.updatedAt,
  });

  SmartPlaylistDefinition copyWith({
    String? id,
    String? name,
    String? description,
    SmartPlaylistRuleGroup? rootGroup,
    SmartPlaylistSortField? sortBy,
    bool? descending,
    int? limit,
    bool clearLimit = false,
    bool? isBuiltIn,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return SmartPlaylistDefinition(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      rootGroup: rootGroup ?? this.rootGroup,
      sortBy: sortBy ?? this.sortBy,
      descending: descending ?? this.descending,
      limit: clearLimit ? null : (limit ?? this.limit),
      isBuiltIn: isBuiltIn ?? this.isBuiltIn,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'description': description,
    'rootGroup': rootGroup.toJson(),
    'sortBy': sortBy.name,
    'descending': descending,
    if (limit != null) 'limit': limit,
    'isBuiltIn': isBuiltIn,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  factory SmartPlaylistDefinition.fromJson(Map<String, Object?> json) {
    final sortBy = SmartPlaylistSortField.values.firstWhere(
      (s) => s.name == '${json['sortBy'] ?? ''}',
      orElse: () => SmartPlaylistSortField.addedAt,
    );
    final rawGroup = json['rootGroup'];
    return SmartPlaylistDefinition(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? '未命名智能歌单'}',
      description: '${json['description'] ?? ''}',
      rootGroup: rawGroup is Map
          ? SmartPlaylistRuleGroup.fromJson(rawGroup.cast<String, Object?>())
          : SmartPlaylistRuleGroup(),
      sortBy: sortBy,
      descending: json['descending'] as bool? ?? true,
      limit: (json['limit'] as num?)?.toInt(),
      isBuiltIn: json['isBuiltIn'] as bool? ?? false,
      createdAt:
          DateTime.tryParse('${json['createdAt'] ?? ''}')?.toUtc() ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      updatedAt:
          DateTime.tryParse('${json['updatedAt'] ?? ''}')?.toUtc() ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }

  /// Built-in collector presets ready to run out of the box.
  static List<SmartPlaylistDefinition> builtInPresets() {
    final epoch = DateTime.utc(2026, 1, 1);
    return List<SmartPlaylistDefinition>.unmodifiable(<SmartPlaylistDefinition>[
      SmartPlaylistDefinition(
        id: 'preset_lossless_gems',
        name: '无损母带收藏',
        description: '本地全部可用 FLAC / WAV / ALAC / APE / WV / DSD 曲目',
        isBuiltIn: true,
        sortBy: SmartPlaylistSortField.addedAt,
        descending: true,
        createdAt: epoch,
        updatedAt: epoch,
        rootGroup: SmartPlaylistRuleGroup(
          combinator: SmartPlaylistCombinator.all,
          conditions: <SmartPlaylistCondition>[
            SmartPlaylistCondition(
              field: SmartPlaylistField.isLossless,
              operator: SmartPlaylistOperator.isTrue,
            ),
            SmartPlaylistCondition(
              field: SmartPlaylistField.isMissing,
              operator: SmartPlaylistOperator.isFalse,
            ),
          ],
        ),
      ),
      SmartPlaylistDefinition(
        id: 'preset_underground_and_experimental',
        name: '地下 / 实验 / 后朋克精选',
        description:
            '自动聚合 Post-Punk、No Wave、Krautrock、Noise、Free Jazz、先锋与日系地下标签',
        isBuiltIn: true,
        sortBy: SmartPlaylistSortField.year,
        descending: false,
        createdAt: epoch,
        updatedAt: epoch,
        rootGroup: SmartPlaylistRuleGroup(
          combinator: SmartPlaylistCombinator.all,
          conditions: <SmartPlaylistCondition>[
            SmartPlaylistCondition(
              field: SmartPlaylistField.isMissing,
              operator: SmartPlaylistOperator.isFalse,
            ),
          ],
          subgroups: <SmartPlaylistRuleGroup>[
            SmartPlaylistRuleGroup(
              combinator: SmartPlaylistCombinator.any,
              conditions: <SmartPlaylistCondition>[
                SmartPlaylistCondition(
                  field: SmartPlaylistField.genre,
                  operator: SmartPlaylistOperator.matchesRegex,
                  stringValue:
                      r'post[\s-]?punk|no[\s-]?wave|krautrock|noise|industrial|avant|experimental|free[\s-]?(jazz|improv)|psychedelic|shoegaze|tape|outsider|art[\s-]?(rock|pop)|new[\s-]?wave',
                ),
                SmartPlaylistCondition(
                  field: SmartPlaylistField.sourcePath,
                  operator: SmartPlaylistOperator.matchesRegex,
                  stringValue:
                      r'psf|siltbreeze|sublime|rallizes|hijokaidan|murahachibu|jagatara|krautrock|no[\s_-]?wave|experimental',
                ),
              ],
            ),
          ],
        ),
      ),
      SmartPlaylistDefinition(
        id: 'preset_recently_added',
        name: '近 30 天新入库',
        description: '最近 30 天新增到本地曲库的音轨',
        isBuiltIn: true,
        sortBy: SmartPlaylistSortField.addedAt,
        descending: true,
        limit: 100,
        createdAt: epoch,
        updatedAt: epoch,
        rootGroup: SmartPlaylistRuleGroup(
          combinator: SmartPlaylistCombinator.all,
          conditions: <SmartPlaylistCondition>[
            SmartPlaylistCondition(
              field: SmartPlaylistField.daysSinceAdded,
              operator: SmartPlaylistOperator.lessOrEqual,
              numberValue: 30,
            ),
            SmartPlaylistCondition(
              field: SmartPlaylistField.isMissing,
              operator: SmartPlaylistOperator.isFalse,
            ),
          ],
        ),
      ),
      SmartPlaylistDefinition(
        id: 'preset_epic_long_tracks',
        name: '史诗长曲（≥ 8 分钟）',
        description: '适合深度沉浸聆听的长篇即兴、迷幻、后摇与实验音轨',
        isBuiltIn: true,
        sortBy: SmartPlaylistSortField.durationMs,
        descending: true,
        createdAt: epoch,
        updatedAt: epoch,
        rootGroup: SmartPlaylistRuleGroup(
          combinator: SmartPlaylistCombinator.all,
          conditions: <SmartPlaylistCondition>[
            SmartPlaylistCondition(
              field: SmartPlaylistField.durationSeconds,
              operator: SmartPlaylistOperator.greaterOrEqual,
              numberValue: 480,
            ),
            SmartPlaylistCondition(
              field: SmartPlaylistField.isMissing,
              operator: SmartPlaylistOperator.isFalse,
            ),
          ],
        ),
      ),
      SmartPlaylistDefinition(
        id: 'preset_unplayed_vault',
        name: '尘封未播曲库',
        description: '已收藏但尚未完整播放过的曲目，随机发掘冷门宝藏',
        isBuiltIn: true,
        sortBy: SmartPlaylistSortField.randomSeeded,
        descending: false,
        limit: 80,
        createdAt: epoch,
        updatedAt: epoch,
        rootGroup: SmartPlaylistRuleGroup(
          combinator: SmartPlaylistCombinator.all,
          conditions: <SmartPlaylistCondition>[
            SmartPlaylistCondition(
              field: SmartPlaylistField.playCount,
              operator: SmartPlaylistOperator.equals,
              numberValue: 0,
            ),
            SmartPlaylistCondition(
              field: SmartPlaylistField.isMissing,
              operator: SmartPlaylistOperator.isFalse,
            ),
          ],
        ),
      ),
      SmartPlaylistDefinition(
        id: 'preset_needs_metadata_cleanup',
        name: '元数据待补全',
        description: '缺少艺人、专辑或封面的音轨，便于集中整理标签',
        isBuiltIn: true,
        sortBy: SmartPlaylistSortField.addedAt,
        descending: true,
        createdAt: epoch,
        updatedAt: epoch,
        rootGroup: SmartPlaylistRuleGroup(
          combinator: SmartPlaylistCombinator.all,
          conditions: <SmartPlaylistCondition>[
            SmartPlaylistCondition(
              field: SmartPlaylistField.isMissing,
              operator: SmartPlaylistOperator.isFalse,
            ),
          ],
          subgroups: <SmartPlaylistRuleGroup>[
            SmartPlaylistRuleGroup(
              combinator: SmartPlaylistCombinator.any,
              conditions: <SmartPlaylistCondition>[
                SmartPlaylistCondition(
                  field: SmartPlaylistField.artist,
                  operator: SmartPlaylistOperator.isEmpty,
                ),
                SmartPlaylistCondition(
                  field: SmartPlaylistField.album,
                  operator: SmartPlaylistOperator.isEmpty,
                ),
                SmartPlaylistCondition(
                  field: SmartPlaylistField.hasArtwork,
                  operator: SmartPlaylistOperator.isFalse,
                ),
              ],
            ),
          ],
        ),
      ),
    ]);
  }
}
