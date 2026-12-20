import 'package:flutter/material.dart';

import 'api.dart';
import 'state.dart';
import 'theme.dart';
import 'screens/today_screen.dart';
import 'screens/trend_screen.dart';
import 'screens/leaderboard_screen.dart';
import 'screens/settings_screen.dart';

void main() {
  runApp(const TokenTrackerMobileApp());
}

class TokenTrackerMobileApp extends StatefulWidget {
  const TokenTrackerMobileApp({super.key});

  @override
  State<TokenTrackerMobileApp> createState() => _TokenTrackerMobileAppState();
}

class _TokenTrackerMobileAppState extends State<TokenTrackerMobileApp> {
  final AppController _controller = AppController();

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return MaterialApp(
          title: 'TokenTracker',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          themeMode: ThemeMode.dark, // dashboard defaults dark
          home: HomeShell(controller: _controller),
        );
      },
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.controller});
  final AppController controller;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  bool _bootStarted = false;

  @override
  void initState() {
    super.initState();
    if (!_bootStarted) {
      _bootStarted = true;
      widget.controller.boot();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('TokenTracker'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => SettingsScreen(controller: widget.controller),
              ),
            ),
          ),
        ],
      ),
      body: IndexedStack(
        index: _index,
        children: [
          TodayScreen(controller: widget.controller),
          TrendScreen(controller: widget.controller),
          LeaderboardScreen(controller: widget.controller),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.today_outlined),
            selectedIcon: Icon(Icons.today),
            label: '今日',
          ),
          NavigationDestination(
            icon: Icon(Icons.trending_up_outlined),
            selectedIcon: Icon(Icons.trending_up),
            label: '趋势',
          ),
          NavigationDestination(
            icon: Icon(Icons.leaderboard_outlined),
            selectedIcon: Icon(Icons.leaderboard),
            label: '排行',
          ),
        ],
      ),
    );
  }
}

/// Shared empty-state for "not signed in": explain the data source and how to
/// connect desktop data — never a blank dashboard without context.
class SignedOutEmpty extends StatelessWidget {
  const SignedOutEmpty({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bolt_outlined, size: 48, color: theme.colorScheme.primary),
            const SizedBox(height: 12),
            Text(
              '登录以查看用量',
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              '移动端读取你账户的跨设备汇总数据。在桌面运行 TokenTracker 并开启云同步后，登录这里即可看到同一份数字；也可以连接自建服务器。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.7)),
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => SettingsScreen(controller: controller),
                ),
              ),
              child: const Text('登录 / 连接自建服务器'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Loading skeleton: card-shaped placeholders approximating the tab layout,
/// so first load doesn't flash a bare spinner in the middle of the screen.
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({super.key, required this.height, this.width});
  final double height;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: height,
      width: width,
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
      ),
    );
  }
}

/// Non-blocking banner shown above stale data when a refresh fails: the user
/// keeps reading the last good snapshot and gets one inline retry affordance.
class StaleErrorBanner extends StatelessWidget {
  const StaleErrorBanner({super.key, required this.error, required this.onRetry});
  final Object error;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final message = error is ApiException && (error as ApiException).authExpired
        ? '登录已过期，部分数据可能未更新'
        : error is ApiException
            ? '${(error as ApiException).message}，以下为上次成功的数据'
            : '刷新失败，以下为上次成功的数据';
    return Material(
      color: theme.colorScheme.errorContainer,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Icon(Icons.cloud_off_outlined,
                size: 20, color: theme.colorScheme.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onErrorContainer),
              ),
            ),
            TextButton(
              onPressed: onRetry,
              child: Text('重试',
                  style: TextStyle(color: theme.colorScheme.onErrorContainer)),
            ),
          ],
        ),
      ),
    );
  }
}

class ErrorRetryView extends StatelessWidget {
  const ErrorRetryView({
    super.key,
    required this.error,
    required this.onRetry,
    this.controller,
  });
  final Object error;
  final Future<void> Function() onRetry;
  final AppController? controller;

  @override
  Widget build(BuildContext context) {
    final expired = error is ApiException && (error as ApiException).authExpired;
    final message = expired
        ? '登录已过期，请重新登录'
        : error is ApiException
            ? (error as ApiException).message
            : '加载失败，请检查网络';
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 12),
          if (expired && controller != null)
            FilledButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => SettingsScreen(controller: controller!),
                ),
              ),
              child: const Text('去登录'),
            )
          else
            OutlinedButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }
}
