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
  String? _message;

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
          ] else ...[
            Text('登录',
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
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
            if (_message != null) ...[
              const SizedBox(height: 8),
              Text(_message!, style: TextStyle(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy ? null : _signIn,
              child: _busy
                  ? const SizedBox(
                      width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('登录'),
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
