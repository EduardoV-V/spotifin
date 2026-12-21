import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/soulsync/server_downloads.dart';
import '../../core/soulsync/soulsync.dart';
import 'server_downloads_page.dart';

/// Seção "SoulSync" das configurações: endereço + chave, testar e salvar.
class SoulSyncSettings extends StatefulWidget {
  const SoulSyncSettings({super.key});
  @override
  State<SoulSyncSettings> createState() => _SoulSyncSettingsState();
}

class _SoulSyncSettingsState extends State<SoulSyncSettings> {
  final _url = TextEditingController();
  final _key = TextEditingController();
  bool _busy = false;
  String? _status;
  bool _ok = false;

  SoulSync get _ss => SoulSync.instance;

  @override
  void initState() {
    super.initState();
    _url.text = _ss.url;
    // A chave salva não é mostrada; campo vazio mantém a atual.
    _ok = _ss.configured;
    if (_ok) _status = 'Conectado';
  }

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _status = null;
    });
    // Sem chave nova digitada: reusa a salva (testa o novo endereço).
    final key = _key.text.trim().isNotEmpty ? _key.text : await _savedKey();
    final err = await _ss.configure(_url.text, key);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _ok = err == null && _ss.configured;
      _status = err ?? (_ss.configured ? 'Conectado' : 'Desativado');
      _url.text = _ss.url;
      _key.clear();
    });
  }

  Future<String> _savedKey() async =>
      _ss.configured ? (_ss.headers['Authorization'] ?? '').replaceFirst('Bearer ', '') : '';

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 16),
      const Text('SoulSync',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      const Text(
          'Busca músicas que não estão no servidor e baixa direto nele; '
          'traz os mixes (Daily Mix etc.).',
          style: TextStyle(color: AppColors.textSecondary)),
      const SizedBox(height: 12),
      TextField(
        controller: _url,
        keyboardType: TextInputType.url,
        onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        decoration: const InputDecoration(
            labelText: 'Endereço do SoulSync', hintText: '192.168.1.10:8008'),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _key,
        obscureText: true,
        onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        decoration: InputDecoration(
            labelText: 'Chave de API (sk_…)',
            hintText: _ss.configured ? 'salva — deixe vazio para manter' : null),
      ),
      const SizedBox(height: 8),
      Row(children: [
        OutlinedButton(
            onPressed: _busy ? null : _save,
            child: Text(_busy ? 'Testando…' : 'Testar e salvar')),
        const SizedBox(width: 12),
        if (_status != null)
          Expanded(
            child: Text(_status!,
                style: TextStyle(
                    color: _ok ? AppColors.accent : Colors.redAccent)),
          ),
      ]),
      ListenableBuilder(
        listenable: ServerDownloads.instance,
        builder: (context, _) {
          if (!_ss.configured && ServerDownloads.instance.items.isEmpty) {
            return const SizedBox.shrink();
          }
          final n = ServerDownloads.instance.activeCount;
          return ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.cloud_download_outlined),
            title: const Text('Downloads no servidor'),
            subtitle: Text(n == 0 ? 'Nenhum em andamento' : '$n em andamento'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const ServerDownloadsPage())),
          );
        },
      ),
    ]);
  }
}
