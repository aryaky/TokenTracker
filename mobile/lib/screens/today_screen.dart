import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api.dart';
import '../format.dart';
import '../main.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';

/// "今日" tab — glance surface: today's tokens / cost, then tap-to-expand
/// provider & model breakdown (per PRODUCT.md: secondary detail deferred).
class TodayScreen extends StatefulWidget {
  const TodayScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> {
  UsageSummary? _today;
  ModelBreakdown? _breakdown;
  Object? _error;
  bool _loading = false;
  String? _staleNote;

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
        _today = null;
        _breakdown = null;
        _error = null;
        _staleNote = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = widget.controller.api;
      // Cold start / first load with an empty screen: paint the last cached
      // snapshot immediately (offline note), then refresh over the network.
      // (Done inside _load, not initState: boot() completes async, so
      // signedIn is still false when initState runs.)
      if (_today == null) {
        final cached = await api.loadCachedSummary();
        if (cached != null && mounted) {
          setState(() {
            _today = cached.$1;
            _staleNote =
                '离线数据 · ${DateTime.fromMillisecondsSinceEpoch(cached.$2).toString().substring(5, 16)}';
          });
        }
      }
      final today = api.today();
      final results = await Future.wait([
        api.fetchSummary(from: today, to: today),
        api.fetchModelBreakdown(from: today, to: today),
      ]);
      if (!mounted) return;
      setState(() {
        _today = results[0] as UsageSummary;
        _breakdown = results[1] as ModelBreakdown;
        _loading = false;
        _staleNote = null;
      });
      _publishWidgetSnapshot(results[0] as UsageSummary);
    } catch (e) {
      if (!mounted) return;
      final expired = e is ApiException && e.authExpired;
      // Refresh failure with data already on screen: keep the stale snapshot
      // and surface a non-blocking banner instead of blanking the tab.
      if (_today != null && !expired) {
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

  /// Pull-to-refresh with explicit outcome feedback (banner alone is easy to
  /// miss when the list is scrolled).
  Future<void> _onPullRefresh() async {
    await _load();
    if (!mounted) return;
    final e = _error;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 2),
      content: Text(e == null
          ? '已更新至 ${DateTime.now().toString().substring(11, 16)}'
          : '刷新失败，显示的是上次成功的数据'),
    ));
  }

  /// Feed the Android "今日" home-screen widget (no-op on iOS/other platforms;
  /// the MethodChannel call fails silently there).
  Future<void> _publishWidgetSnapshot(UsageSummary summary) async {
    try {
      final totals = summary.totals;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'widget.snapshot',
        jsonEncode({
          'tokens': formatTokens(totals.totalTokens),
          'cost': formatCost(totals.totalCostUsd),
          'date': summary.to,
        }),
      );
      if (defaultTargetPlatform == TargetPlatform.android) {
        await const MethodChannel('tokentracker/widget').invokeMethod('refresh');
      }
    } catch (_) {
      // Widget is a nicety; never fail the screen because of it.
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
    if (_loading && _today == null) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: const [
          SkeletonBox(height: 140),
          SkeletonBox(height: 96),
          SkeletonBox(height: 160),
          Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ],
      );
    }
    if (_error != null && _today == null) {
      return ErrorRetryView(
            error: _error!, onRetry: _load, controller: widget.controller,
          );
    }
    final t = _today;
    if (t == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final totals = t.totals;
    return RefreshIndicator(
      onRefresh: _onPullRefresh,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          if (_error != null) ...[
            StaleErrorBanner(error: _error!, onRetry: _load),
            const SizedBox(height: 12),
          ],
          if (_staleNote != null) ...[
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 8),
              child: Text(
                _staleNote!,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: Theme.of(context).colorScheme.primary),
              ),
            ),
          ],
          _heroMetrics(context, totals),
          const SizedBox(height: 12),
          _rollingCard(context, t),
          const SizedBox(height: 12),
          _breakdownSection(context),
        ],
      ),
    );
  }

  Widget _heroMetrics(BuildContext context, TokenTotals totals) {
    final theme = Theme.of(context);
    final tokensText = formatTokens(totals.totalTokens);
    return LayoutBuilder(builder: (context, constraints) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('今日 tokens',
                  style: theme.textTheme.labelMedium
                      ?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.6))),
              TTNumber(
                tokensText,
                style: TextStyle(
                  fontSize: bigMetricFontSize(constraints.maxWidth - 32, tokensText.length),
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _miniStat(context, '花费', formatCost(totals.totalCostUsd),
                      highlight: true),
                  const SizedBox(width: 24),
                  _miniStat(context, '会话', '${totals.conversationCount}'),
                  const SizedBox(width: 24),
                  _miniStat(context, '输入/输出',
                      '${formatTokens(totals.inputTokens)}/${formatTokens(totals.outputTokens)}'),
                ],
              ),
            ],
          ),
        ),
      );
    });
  }

  Widget _miniStat(BuildContext context, String label, String value,
      {bool highlight = false}) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: theme.textTheme.labelSmall
                ?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.6))),
        TTNumber(
          value,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: highlight ? theme.colorScheme.primary : theme.colorScheme.onSurface,
          ),
        ),
      ],
    );
  }

  Widget _rollingCard(BuildContext context, UsageSummary t) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('滚动窗口', style: theme.textTheme.labelMedium),
            const SizedBox(height: 8),
            _rollingRow(context, '近 7 天', t.last7d),
            const SizedBox(height: 6),
            _rollingRow(context, '近 30 天', t.last30d),
          ],
        ),
      ),
    );
  }

  Widget _rollingRow(BuildContext context, String label, RollingPeriod r) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 13)),
        TTNumber(
          '${formatTokens(r.totals.totalTokens)} · ${r.activeDays} 活跃天',
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
        ),
      ],
    );
  }

  Widget _breakdownSection(BuildContext context) {
    final b = _breakdown;
    if (b == null || b.sources.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text('今日暂无按 provider 的明细',
              style: Theme.of(context).textTheme.bodyMedium),
        ),
      );
    }
    final theme = Theme.of(context);
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text('按 provider（点开看模型）', style: theme.textTheme.labelMedium),
          ),
          for (final s in b.sources)
            ExpansionTile(
              title: Text(s.source),
              subtitle: TTNumber(
                formatTokens(s.totals.totalTokens) +
                    (s.totals.totalCostUsd != null ? ' · ${formatCost(s.totals.totalCostUsd)}' : ''),
                style: const TextStyle(fontSize: 13),
              ),
              tilePadding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final m in s.models)
                  ListTile(
                    dense: true,
                    title: Text(m.model, style: const TextStyle(fontSize: 13)),
                    trailing: TTNumber(formatTokens(m.totals.totalTokens),
                        style: const TextStyle(fontSize: 13)),
                  ),
              ],
            ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}
