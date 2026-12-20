import 'package:flutter/material.dart';

import '../format.dart';
import '../main.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import 'settings_screen.dart';

/// "排行" tab: public leaderboard, two visible columns only
/// (name + tokens) per DESIGN.md mobile table rule; rank is the row index.
class LeaderboardScreen extends StatefulWidget {
  const LeaderboardScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<LeaderboardScreen> createState() => _LeaderboardScreenState();
}

class _LeaderboardScreenState extends State<LeaderboardScreen> {
  LeaderboardData? _data;
  Object? _error;
  bool _loading = false;
  String _period = 'month';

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
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await widget.controller.api
          .fetchLeaderboard(period: _period, limit: 25);
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return ErrorRetryView(
            error: _error!, onRetry: _load, controller: widget.controller,
          );
    }
    final d = _data;
    final theme = Theme.of(context);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final p in const [('week', '本周'), ('month', '本月'), ('total', '累计')]) ...[
                  SegmentedButton<String>(
                    segments: [ButtonSegment(value: p.$1, label: Text(p.$2))],
                    selected: {_period},
                    showSelectedIcon: false,
                    onSelectionChanged: (s) {
                      if (s.isNotEmpty) {
                        setState(() => _period = s.first);
                        _load();
                      }
                    },
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          if (!widget.controller.signedIn)
            Card(
              child: ListTile(
                dense: true,
                title: const Text('登录后这里会标出你的名次',
                    style: TextStyle(fontSize: 13)),
                trailing: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => SettingsScreen(controller: widget.controller),
                    ),
                  ),
                  child: const Text('去登录'),
                ),
              ),
            )
          else if (d?.me != null)
            _meCard(theme, d!.me!),
          if (d != null)
            Card(
              child: Column(
                children: [
                  for (final e in d.entries)
                    ListTile(
                      dense: true,
                      leading: SizedBox(
                        width: 34,
                        child: TTNumber('${e.rank}',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: e.isMe
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                            )),
                      ),
                      title: Text(
                        e.displayName,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: e.isMe ? FontWeight.w700 : FontWeight.w400,
                          color: e.isMe ? theme.colorScheme.primary : null,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: TTNumber(formatTokens(e.totalTokens),
                          style: const TextStyle(fontSize: 13)),
                      onTap: () => _showProfile(context, e),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _meCard(ThemeData theme, LeaderboardEntry me) {
    return Card(
      child: ListTile(
        title: Text('我的名次', style: theme.textTheme.labelMedium),
        subtitle: TTNumber('第 ${me.rank} 名 · ${formatTokens(me.totalTokens)} tokens',
            style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.primary)),
      ),
    );
  }

  void _showProfile(BuildContext context, LeaderboardEntry e) {
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(e.displayName,
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              TTNumber('第 ${e.rank} 名 · ${formatTokens(e.totalTokens)} tokens',
                  style: const TextStyle(fontSize: 14)),
              const SizedBox(height: 12),
              Text('完整个人主页请在网页版查看',
                  style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}
