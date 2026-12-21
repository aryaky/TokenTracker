import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import '../state.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  late final TextEditingController _base =
      TextEditingController(text: widget.controller.customBase);
  final _anon = TextEditingController();
  bool _busy = false;
  bool _showPassword = false;
  String? _message;
  String? _lastRun;

  @override
  void initState() {
    super.initState();
    widget.controller.lastBackgroundRunLabel().then((v) {
      if (mounted && v != null) setState(() => _lastRun = v);
    });
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _base.dispose();
    _anon.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await widget.controller.signIn(_email.text, _password.text);
      if (!mounted) return;
      Navigator.of(context).pop();
    } on ApiException catch (e) {
      setState(() => _message = e.message);
    } catch (_) {
      setState(() => _message = '网络错误，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signInWithGitHub() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await widget.controller.signInWithGitHub();
      if (!mounted) return;
      Navigator.of(context).pop();
    } on ApiException catch (e) {
      setState(() => _message = e.message);
    } catch (e) {
      final s = '$e';
      // The plugin's cancel/no-activity errors are verbose; keep it short.
      setState(() => _message = s.contains('flutter_web_auth_2')
          ? '登录未完成（浏览器或 GitHub app 未返回），请重试'
          : 'GitHub 登录失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Saved-account rows: tap to switch without re-auth, swipe-free long-press
  /// to forget. Shown for both signed-in (other accounts) and signed-out
  /// states, so logging out of one account doesn't hide the others.
  List<Widget> _accountSwitchCards() {
    final current = widget.controller.api.session?.userId;
    final accounts = <({String userId, String label})>[
      for (final a in widget.controller.savedAccounts)
        if (a['userId'] is String && a['userId'] != current)
          (
            userId: a['userId'] as String,
            label: '${a['email'] ?? '${(a['userId'] as String).substring(0, 8)}…'}',
          ),
    ];
    if (accounts.isEmpty) return const [];
    final theme = Theme.of(context);
    return [
      const SizedBox(height: 8),
      Text('此设备上的其他账号',
          style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      for (final a in accounts)
        Card(
          child: ListTile(
            dense: true,
            title: Text(a.label, style: const TextStyle(fontSize: 13)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => _switchAccount(a.userId),
                  child: const Text('切换'),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: '移除此账号',
                  onPressed: () async {
                    await widget.controller.forgetAccount(a.userId);
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
          ),
        ),
    ];
  }

  Future<void> _switchAccount(String userId) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    final ok = await widget.controller.switchAccount(userId);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      Navigator.of(context).pop();
    } else {
      setState(() => _message = '该账号登录已过期，请重新登录');
    }
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = widget.controller.signedIn;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (signedIn) ...[
            Card(
              child: ListTile(
                title: Text(widget.controller.api.session?.userId != null
                    ? '已登录（账户 ${widget.controller.api.session!.userId!.substring(0, 8)}…）'
                    : '已登录'),
                trailing: TextButton(
                  onPressed: () async {
                    await widget.controller.signOut();
                    if (mounted) setState(() {});
                  },
                  child: const Text('退出登录'),
                ),
              ),
            ),
            ..._accountSwitchCards(),
          ] else ...[
            Text('登录',
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _busy ? null : _signInWithGitHub,
              icon: const Icon(Icons.login),
              label: const Text('使用 GitHub 登录'),
            ),
            Text('手机装有 GitHub app 时会自动转为 app 一键授权。',
                style: theme.textTheme.bodySmall),
            if (_message != null) ...[
              const SizedBox(height: 8),
              Text(_message!, style: TextStyle(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 16),
            ..._accountSwitchCards(),
            Text('或使用邮箱密码',
                style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            if (!_showPassword)
              TextButton(
                onPressed: () => setState(() => _showPassword = true),
                child: const Text('展开邮箱密码登录'),
              )
            else ...[
              TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: '邮箱', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _password,
                obscureText: true,
                decoration: const InputDecoration(labelText: '密码', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _busy ? null : _signIn,
                child: _busy
                    ? const SizedBox(
                        width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('邮箱密码登录'),
              ),
            ],
          ],
          const SizedBox(height: 24),
          Text('自动刷新',
              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
          Text(
            '前台按间隔自动刷新今日数据；安卓另有后台周期刷新（含桌面小组件，无需打开 app）。',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          SegmentedButton<int>(
            segments: [
              for (final m in kRefreshIntervalsMinutes)
                ButtonSegment(
                  value: m,
                  label: Text(refreshIntervalLabel(m), style: const TextStyle(fontSize: 12)),
                ),
            ],
            selected: {widget.controller.refreshIntervalMinutes},
            showSelectedIcon: false,
            onSelectionChanged: (s) async {
              await widget.controller.setRefreshInterval(s.first);
              if (!mounted) return;
              setState(() {});
            },
          ),
          if (defaultTargetPlatform == TargetPlatform.android) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                OutlinedButton(
                  onPressed: () async {
                    await widget.controller.runBackgroundRefreshNow();
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('后台刷新已触发，稍候查看小组件')),
                    );
                    // The worker runs asynchronously; give it a few seconds
                    // then read back its result status.
                    String? label;
                    for (var i = 0; i < 5 && label == null; i++) {
                      await Future<void>.delayed(const Duration(seconds: 2));
                      label = await widget.controller.lastBackgroundRunLabel();
                    }
                    label ??= await widget.controller.refreshChannelAlive()
                        ? '已触发，未读到状态写入'
                        : '本地刷新通道不可用';
                    if (mounted) setState(() => _lastRun = label);
                  },
                  child: const Text('立即后台刷新'),
                ),
                if (_lastRun != null) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(_lastRun!,
                        style: theme.textTheme.bodySmall,
                        overflow: TextOverflow.ellipsis),
                  ),
                ],
              ],
            ),
          ],
          const SizedBox(height: 24),
          Text('自建服务器（可选）',
              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
          Text(
            '把数据源指向自己部署的实例（与桌面 serve 同一后端）。留空 = 使用官方云。',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _base,
            decoration: const InputDecoration(
              labelText: 'Base URL（如 https://backend.example.com）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _anon,
            decoration: const InputDecoration(
              labelText: 'Anon key（自建必填）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              await widget.controller
                  .setCustomBackend(_base.text, _anon.text);
              if (!mounted) return;
              setState(() {});
              messenger.showSnackBar(
                SnackBar(content: Text(_base.text.trim().isEmpty ? '已切回官方云' : '已切换到自建服务器')),
              );
            },
            child: const Text('保存数据源'),
          ),
        ],
      ),
    );
  }
}
