/// Response models mirroring the shared snake_case API schema used by
/// TokenTrackerBar (Swift) and dashboard (TS). Every field is optional with a
/// default, matching the Mac client's decodeIfPresent semantics.
library;

int _i(Object? v) => switch (v) {
      int n => n,
      double d => d.round(),
      String s => int.tryParse(s) ?? 0,
      _ => 0,
    };

double? _dOpt(Object? v) => switch (v) {
      num n => n.toDouble(),
      String s => double.tryParse(s),
      _ => null,
    };

class TokenTotals {
  const TokenTotals({
    this.totalTokens = 0,
    this.billableTotalTokens = 0,
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cachedInputTokens = 0,
    this.cacheCreationInputTokens = 0,
    this.reasoningOutputTokens = 0,
    this.conversationCount = 0,
    this.totalCostUsd,
  });

  final int totalTokens;
  final int billableTotalTokens;
  final int inputTokens;
  final int outputTokens;
  final int cachedInputTokens;
  final int cacheCreationInputTokens;
  final int reasoningOutputTokens;
  final int conversationCount;
  final double? totalCostUsd;

  factory TokenTotals.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const TokenTotals();
    return TokenTotals(
      totalTokens: _i(j['total_tokens']),
      billableTotalTokens: _i(j['billable_total_tokens']),
      inputTokens: _i(j['input_tokens']),
      outputTokens: _i(j['output_tokens']),
      cachedInputTokens: _i(j['cached_input_tokens']),
      cacheCreationInputTokens: _i(j['cache_creation_input_tokens']),
      reasoningOutputTokens: _i(j['reasoning_output_tokens']),
      conversationCount: _i(j['conversation_count']),
      totalCostUsd: _dOpt(j['total_cost_usd']),
    );
  }
}

class RollingPeriod {
  const RollingPeriod({
    this.activeDays = 0,
    this.totals = const TokenTotals(),
  });
  final int activeDays;
  final TokenTotals totals;

  factory RollingPeriod.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const RollingPeriod();
    return RollingPeriod(
      activeDays: _i(j['active_days']),
      totals: TokenTotals.fromJson(j['totals'] as Map<String, dynamic>?),
    );
  }
}

class UsageSummary {
  const UsageSummary({
    this.from = '',
    this.to = '',
    this.days = 0,
    this.totals = const TokenTotals(),
    this.last7d = const RollingPeriod(),
    this.last30d = const RollingPeriod(),
  });
  final String from;
  final String to;
  final int days;
  final TokenTotals totals;
  final RollingPeriod last7d;
  final RollingPeriod last30d;

  factory UsageSummary.fromJson(Map<String, dynamic> j) {
    final rolling = (j['rolling'] ?? const <String, dynamic>{})
        as Map<String, dynamic>;
    return UsageSummary(
      from: '${j['from'] ?? ''}',
      to: '${j['to'] ?? ''}',
      days: _i(j['days']),
      totals: TokenTotals.fromJson(j['totals'] as Map<String, dynamic>?),
      last7d: RollingPeriod.fromJson(rolling['last_7d'] as Map<String, dynamic>?),
      last30d:
          RollingPeriod.fromJson(rolling['last_30d'] as Map<String, dynamic>?),
    );
  }
}

class DailyEntry {
  const DailyEntry({
    required this.day,
    this.totals = const TokenTotals(),
  });
  final String day;
  final TokenTotals totals;

  factory DailyEntry.fromJson(Map<String, dynamic> j) => DailyEntry(
        day: '${j['day'] ?? ''}',
        totals: TokenTotals.fromJson(j),
      );
}

class MonthlyEntry {
  const MonthlyEntry({required this.month, this.totals = const TokenTotals()});
  final String month;
  final TokenTotals totals;

  factory MonthlyEntry.fromJson(Map<String, dynamic> j) => MonthlyEntry(
        month: '${j['month'] ?? ''}',
        totals: TokenTotals.fromJson(j),
      );
}

class HeatmapCell {
  const HeatmapCell({
    required this.day,
    this.totalTokens = 0,
    this.level = 0,
  });
  final String day;
  final int totalTokens;
  final int level;

  factory HeatmapCell.fromJson(Map<String, dynamic> j) => HeatmapCell(
        day: '${j['day'] ?? ''}',
        totalTokens: _i(j['total_tokens']),
        level: _i(j['level']),
      );
}

class HeatmapData {
  const HeatmapData({
    this.from = '',
    this.to = '',
    this.activeDays = 0,
    this.streakDays = 0,
    this.weeks = const [],
  });
  final String from;
  final String to;
  final int activeDays;
  final int streakDays;
  final List<List<HeatmapCell?>> weeks;

  factory HeatmapData.fromJson(Map<String, dynamic> j) => HeatmapData(
        from: '${j['from'] ?? ''}',
        to: '${j['to'] ?? ''}',
        activeDays: _i(j['active_days']),
        streakDays: _i(j['streak_days']),
        weeks: [
          for (final week in (j['weeks'] as List? ?? const []))
            [
              for (final cell in (week as List? ?? const []))
                cell == null
                    ? null
                    : HeatmapCell.fromJson(cell as Map<String, dynamic>),
            ],
        ],
      );
}

class ModelEntry {
  const ModelEntry({this.model = '', this.modelId = '', this.totals = const TokenTotals()});
  final String model;
  final String modelId;
  final TokenTotals totals;

  factory ModelEntry.fromJson(Map<String, dynamic> j) => ModelEntry(
        model: '${j['model'] ?? ''}',
        modelId: '${j['model_id'] ?? ''}',
        totals: TokenTotals.fromJson(j['totals'] as Map<String, dynamic>?),
      );
}

class SourceBreakdown {
  const SourceBreakdown({this.source = '', this.totals = const TokenTotals(), this.models = const []});
  final String source;
  final TokenTotals totals;
  final List<ModelEntry> models;

  factory SourceBreakdown.fromJson(Map<String, dynamic> j) => SourceBreakdown(
        source: '${j['source'] ?? ''}',
        totals: TokenTotals.fromJson(j['totals'] as Map<String, dynamic>?),
        models: [
          for (final m in (j['models'] as List? ?? const []))
            ModelEntry.fromJson(m as Map<String, dynamic>),
        ],
      );
}

class ModelBreakdown {
  const ModelBreakdown({this.sources = const []});
  final List<SourceBreakdown> sources;

  factory ModelBreakdown.fromJson(Map<String, dynamic> j) => ModelBreakdown(
        sources: [
          for (final s in (j['sources'] as List? ?? const []))
            SourceBreakdown.fromJson(s as Map<String, dynamic>),
        ],
      );
}

class LeaderboardEntry {
  const LeaderboardEntry({
    this.rank = 0,
    this.displayName = '',
    this.totalTokens = 0,
    this.isMe = false,
  });
  final int rank;
  final String displayName;
  final int totalTokens;
  final bool isMe;

  factory LeaderboardEntry.fromJson(Map<String, dynamic> j) => LeaderboardEntry(
        rank: _i(j['rank']),
        displayName: '${j['display_name'] ?? j['username'] ?? '—'}',
        totalTokens: _i(j['total_tokens']),
        isMe: j['is_me'] == true,
      );
}

class LeaderboardData {
  const LeaderboardData({
    this.entries = const [],
    this.me,
    this.totalEntries = 0,
  });
  final List<LeaderboardEntry> entries;
  final LeaderboardEntry? me;
  final int totalEntries;

  factory LeaderboardData.fromJson(Map<String, dynamic> j) => LeaderboardData(
        entries: [
          for (final e in (j['entries'] as List? ?? const []))
            LeaderboardEntry.fromJson(e as Map<String, dynamic>),
        ],
        me: j['me'] == null
            ? null
            : LeaderboardEntry.fromJson(j['me'] as Map<String, dynamic>),
        totalEntries: _i(j['total_entries']),
      );
}
