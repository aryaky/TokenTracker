import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';

/// "趋势" tab: single horizontal-scroll segment row (never wraps),
/// 52-week heatmap, monthly comparison bars.
class TrendScreen extends StatefulWidget {
  const TrendScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<TrendScreen> createState() => _TrendScreenState();
}

enum _Range { daily30, daily90, monthly12 }

class _TrendScreenState extends State<TrendScreen> {
  _Range _range = _Range.daily30;
  HeatmapData? _heatmap;
  List<DailyEntry> _daily = const [];
  List<MonthlyEntry> _monthly = const [];
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
    widget.controller.addListener(_onSessionChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onSessionChanged);
    super.dispose();
  }

  void _onSessionChanged() {
    if (mounted) setState(_load);
  }

  Future<void> _load() async {
    if (!widget.controller.signedIn) {
      setState(() {
        _heatmap = null;
        _daily = const [];
        _monthly = const [];
        _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = widget.controller.api;
      final heatmap = api.fetchHeatmap(weeks: 52);
      final List<DailyEntry> daily;
      final List<MonthlyEntry> monthly;
      switch (_range) {
        case _Range.daily30:
          daily = await api.fetchDaily(from: api.daysAgo(29), to: api.today());
          monthly = const [];
        case _Range.daily90:
          daily = await api.fetchDaily(from: api.daysAgo(89), to: api.today());
          monthly = const [];
        case _Range.monthly12:
          daily = const [];
          monthly = await api.fetchMonthly(
              from: api.daysAgo(365), to: api.today());
      }
      final hm = await heatmap;
      if (!mounted) return;
      setState(() {
        _heatmap = hm;
        _daily = daily;
        _monthly = monthly;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      // Keep the last good charts when a refresh fails; surface a banner.
      if (_heatmap != null && !(e is ApiException && e.authExpired)) {
        setState(() {
          _error = e;
          _loading = false;
        });
        return;
      }
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.controller.ready) {
      return const Center(child: CircularProgressIndicator());
    }
    if (!widget.controller.signedIn) {
      return SignedOutEmpty(controller: widget.controller);
    }
    if (_loading && _heatmap == null) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: const [
          SkeletonBox(height: 40),
          SkeletonBox(height: 180),
          SkeletonBox(height: 200),
          Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ],
      );
    }
    if (_error != null && _heatmap == null) {
      return ErrorRetryView(
            error: _error!, onRetry: _load, controller: widget.controller,
          );
    }
    return RefreshIndicator(
      onRefresh: () async {
        await _load();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(_error == null ? '已更新' : '刷新失败，显示的是上次成功的数据'),
        ));
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          if (_error != null) ...[
            StaleErrorBanner(error: _error!, onRetry: _load),
            const SizedBox(height: 12),
          ],
          _segmentRow(),
          const SizedBox(height: 12),
          if (_heatmap != null) _heatmapCard(_heatmap!),
          const SizedBox(height: 12),
          if (_daily.isNotEmpty) _dailyTrendCard(),
          if (_monthly.isNotEmpty) _monthlyBarsCard(),
        ],
      ),
    );
  }

  /// DESIGN.md: single horizontal-scroll row, never flex-wrap into stacks.
  Widget _segmentRow() {
    const labels = {_Range.daily30: '近 30 天', _Range.daily90: '近 90 天', _Range.monthly12: '近 12 个月'};
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final r in _Range.values) ...[
            SegmentedButton<_Range>(
              segments: [ButtonSegment(value: r, label: Text(labels[r]!))],
              selected: {_range},
              showSelectedIcon: false,
              onSelectionChanged: (s) {
                if (s.isNotEmpty) {
                  setState(() => _range = s.first);
                  _load();
                }
              },
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }

  Widget _heatmapCard(HeatmapData h) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('52 周活跃热力图', style: theme.textTheme.labelMedium),
            const SizedBox(height: 4),
            TTNumber('活跃 ${h.activeDays} 天 · 连续 ${h.streakDays} 天',
                style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 12),
            _HeatmapGrid(weeks: h.weeks),
          ],
        ),
      ),
    );
  }

  Widget _dailyTrendCard() {
    final theme = Theme.of(context);
    final maxT = _daily.fold<int>(0, (m, e) => e.totals.totalTokens > m ? e.totals.totalTokens : m);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('每日 tokens', style: theme.textTheme.labelMedium),
            const SizedBox(height: 12),
            SizedBox(height: 140, child: _BarsChart(
              values: [for (final e in _daily) e.totals.totalTokens.toDouble()],
              maxValue: maxT.toDouble(),
              labels: [
                for (var i = 0; i < _daily.length; i++)
                  if (i % (_daily.length ~/ 5) == 0) _daily[i].day.substring(5) else '',
              ],
            )),
          ],
        ),
      ),
    );
  }

  Widget _monthlyBarsCard() {
    final theme = Theme.of(context);
    final maxT = _monthly.fold<int>(0, (m, e) => e.totals.totalTokens > m ? e.totals.totalTokens : m);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('每月 tokens', style: theme.textTheme.labelMedium),
            const SizedBox(height: 12),
            SizedBox(height: 160, child: _BarsChart(
              values: [for (final e in _monthly) e.totals.totalTokens.toDouble()],
              maxValue: maxT.toDouble(),
              labels: [for (final e in _monthly) e.month.substring(5)],
            )),
          ],
        ),
      ),
    );
  }
}

class _HeatmapGrid extends StatelessWidget {
  const _HeatmapGrid({required this.weeks});
  final List<List<HeatmapCell?>> weeks;

  static int _levelOf(HeatmapCell? cell) {
    final l = cell?.level ?? 0;
    return l < 0 ? 0 : (l > 4 ? 4 : l);
  }

  static const double cell = 10;
  static const double gap = 2.5;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final week in weeks)
            Padding(
              padding: const EdgeInsets.only(right: gap),
              child: Column(
                children: [
                  for (final cellData in week)
                    Padding(
                      padding: const EdgeInsets.only(bottom: gap),
                      child: Container(
                        width: cell,
                        height: cell,
                        decoration: BoxDecoration(
                          color: TTColors.heatLevels[_levelOf(cellData)],
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _BarsChart extends StatelessWidget {
  const _BarsChart({
    required this.values,
    required this.maxValue,
    required this.labels,
  });
  final List<double> values;
  final double maxValue;
  final List<String> labels;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return CustomPaint(
      painter: _BarsPainter(
        values: values,
        maxValue: maxValue,
        color: theme.colorScheme.primary,
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final l in labels)
                SizedBox(
                  width: 34,
                  child: Text(l,
                      style: const TextStyle(fontSize: 9),
                      textAlign: TextAlign.center),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.values,
    required this.maxValue,
    required this.color,
  });
  final List<double> values;
  final double maxValue;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || maxValue <= 0) return;
    final chartHeight = size.height - 16;
    final paint = Paint()..color = color;
    final barWidth = size.width / values.length;
    for (var i = 0; i < values.length; i++) {
      final h = (values[i] / maxValue) * chartHeight;
      final left = i * barWidth + barWidth * 0.15;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(left, chartHeight - h, left + barWidth * 0.7, chartHeight),
          const Radius.circular(2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.values != values || old.maxValue != maxValue || old.color != color;
}
