import 'package:flutter/material.dart';

import '../../app/app_scope.dart';
import '../../app/theme.dart';
import '../../core/soulsync/playlist_import.dart';
import '../../core/soulsync/server_downloads.dart';
import '../../core/soulsync/soulsync.dart';
import '../../widgets/smooth_scroll.dart';
import '../../widgets/track_tile.dart';
import '../soulsync/remote_track_tile.dart';

/// Importar uma playlist de outro serviço (Spotify, Deezer, Tidal, YouTube,
/// Apple Music) por link.
///
/// Mostra o que já está no servidor e o que falta. Por padrão só manda
/// baixar as que faltam; criar a playlist no Jellyfin é opcional. Se tudo já
/// estiver no servidor, a única ação é criar a playlist com essas faixas.
class ImportPlaylistPage extends StatefulWidget {
  final String? url;
  const ImportPlaylistPage({super.key, this.url});

  @override
  State<ImportPlaylistPage> createState() => _ImportPlaylistPageState();
}

class _ImportPlaylistPageState extends State<ImportPlaylistPage> {
  final _urlCtl = TextEditingController();
  final _nameCtl = TextEditingController();
  ExternalPlaylist? _pl;
  List<ImportRow>? _rows;
  String? _status;
  String? _error;
  bool _busy = false;
  bool _create = false;
  bool _download = true;
  bool _monitor = false;

  @override
  void initState() {
    super.initState();
    if (widget.url != null) {
      _urlCtl.text = widget.url!;
      WidgetsBinding.instance.addPostFrameCallback((_) => _read());
    }
  }

  @override
  void dispose() {
    _urlCtl.dispose();
    _nameCtl.dispose();
    super.dispose();
  }

  int get _have => _rows?.where((r) => r.onServer).length ?? 0;
  int get _missing => (_rows?.length ?? 0) - _have;

  Future<void> _read() async {
    final url = _urlCtl.text.trim();
    if (url.isEmpty || _busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final client = AppScope.of(context).client;
    setState(() {
      _busy = true;
      _error = null;
      _pl = null;
      _rows = null;
      _status = 'Lendo a playlist pelo SoulSync…';
    });
    try {
      final pl = await SoulSync.instance.readPlaylist(url);
      if (!mounted) return;
      setState(() =>
          _status = 'Comparando ${pl.tracks.length} faixas com o servidor…');
      final rows = await matchWithLibrary(client, pl.tracks);
      if (!mounted) return;
      final missing = rows.where((r) => !r.onServer).length;
      setState(() {
        _pl = pl;
        _rows = rows;
        _nameCtl.text = pl.name;
        // Tudo no servidor: a única coisa útil é criar a playlist.
        _create = missing == 0;
        _download = missing > 0;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
        });
      }
    }
  }

  String get _actionLabel {
    if (_monitor) return 'Monitorar playlist';
    final dl = _download && _missing > 0;
    if (_create && dl) return 'Criar playlist e baixar $_missing';
    if (_create) return 'Criar playlist';
    if (dl) return 'Baixar $_missing no servidor';
    return 'Escolha uma opção';
  }

  bool get _canApply =>
      !_busy &&
      _rows != null &&
      ((_monitor && _nameCtl.text.trim().isNotEmpty) ||
          (_create &&
              _nameCtl.text.trim().isNotEmpty &&
              (_have > 0 || _download)) ||
          (_download && _missing > 0));

  Future<void> _apply() async {
    final pl = _pl, rows = _rows;
    if (pl == null || rows == null || !_canApply) return;
    final scope = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final name = _nameCtl.text.trim();
    setState(() => _busy = true);
    if (_monitor) {
      try {
        setState(() => _status = 'Configurando o monitoramento no SoulSync…');
        await SoulSync.instance.monitor(pl, name);
      } catch (e) {
        if (mounted) {
          setState(() {
            _busy = false;
            _status = null;
            _error = 'Falhou: $e';
          });
        }
        return;
      }
      // O SoulSync cria a playlist no Jellyfin em segundo plano.
      for (final s in const [20, 60, 180]) {
        Future.delayed(Duration(seconds: s), scope.playlists.refresh);
      }
      messenger.showSnackBar(SnackBar(
          content: Text('"$name" monitorada: o SoulSync cria a playlist no '
              'Jellyfin, baixa o que falta e confere novidades a cada '
              '${SoulSync.monitorHours} h')));
      nav.pop();
      return;
    }
    String? pid;
    var sent = 0, notFound = 0;
    try {
      if (_create) {
        setState(() => _status = 'Criando "$name" no Jellyfin…');
        pid = await scope.playlists.createOnServer(name, [
          for (final r in rows)
            if (r.local != null) r.local!
        ]);
      }
      if (_download) {
        final missing = [
          for (final r in rows)
            if (!r.onServer) r.remote
        ];
        for (var i = 0; i < missing.length; i++) {
          if (!mounted) break;
          setState(() =>
              _status = 'Enviando ao SoulSync ${i + 1}/${missing.length}…');
          var t = missing[i];
          // Só o catálogo do Deezer serve para o pedido de download.
          if (pl.source != 'deezer') {
            RemoteTrack? c;
            try {
              c = await SoulSync.instance.catalogTrack(t);
            } catch (_) {}
            if (c == null) {
              notFound++;
              continue;
            }
            t = c;
          }
          await ServerDownloads.instance.request(t,
              playlistId: pid, playlistName: pid == null ? null : name);
          sent++;
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
          _error = 'Falhou: $e';
        });
      }
      return;
    }
    final parts = [
      if (pid != null) 'Playlist "$name" criada com $_have músicas',
      if (sent > 0) '$sent enviadas ao SoulSync',
      if (notFound > 0) '$notFound não encontradas para baixar',
    ];
    messenger.showSnackBar(SnackBar(content: Text(parts.join(' • '))));
    nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    return Scaffold(
      appBar: AppBar(title: const Text('Importar playlist')),
      body: SmoothListView(
        padding: EdgeInsets.only(bottom: bottomReserve(context) + 80),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _urlCtl,
                  enabled: !_busy,
                  keyboardType: TextInputType.url,
                  onSubmitted: (_) => _read(),
                  onTapOutside: (_) =>
                      FocusManager.instance.primaryFocus?.unfocus(),
                  decoration: const InputDecoration(
                      hintText: 'Link da playlist (Spotify, Deezer, YouTube…)',
                      prefixIcon: Icon(Icons.link)),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                  onPressed: _busy ? null : _read, child: const Text('Ler')),
            ]),
          ),
          if (!SoulSync.instance.configured)
            const _Note('Configure o SoulSync em Configurações para importar.'),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 12),
                Expanded(child: Text(_status!)),
              ]),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(_error!,
                  style: const TextStyle(color: Colors.redAccent)),
            ),
          if (rows != null) ...[
            _header(),
            _options(),
            const Divider(height: 24),
            for (var i = 0; i < rows.length; i++)
              rows[i].local != null
                  ? TrackTile(track: rows[i].local!, onTap: () => _play(i))
                  : RemoteTrackTile(rows[i].remote),
          ],
        ],
      ),
      bottomNavigationBar: rows == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton(
                  onPressed: _canApply ? _apply : null,
                  style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48)),
                  child: Text(_actionLabel),
                ),
              ),
            ),
    );
  }

  /// Toca a partir da faixa tocada, só com o que já está no servidor.
  void _play(int i) {
    final rows = _rows!;
    final local = [
      for (final r in rows)
        if (r.local != null) r.local!
    ];
    final start = local.indexOf(rows[i].local!);
    AppScope.of(context).player.playQueue(local, start < 0 ? 0 : start);
  }

  Widget _header() {
    final pl = _pl!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(children: [
        RemoteCover(pl.image, size: 72),
        const SizedBox(width: 14),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(pl.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(
                '${pl.tracks.length} músicas • $_have no servidor • $_missing faltando',
                style: const TextStyle(color: AppColors.textSecondary)),
          ]),
        ),
      ]),
    );
  }

  Widget _options() => Column(children: [
        CheckboxListTile(
          value: _monitor,
          onChanged:
              _busy ? null : (v) => setState(() => _monitor = v ?? false),
          title: const Text('Monitorar pelo SoulSync'),
          subtitle: const Text('Cria a playlist no Jellyfin, baixa o que falta e '
              'acompanha a origem a cada ${SoulSync.monitorHours} h, mesmo com o app fechado'),
        ),
        if (_monitor)
          _nameField()
        else ...[
          if (_missing > 0)
            CheckboxListTile(
              value: _download,
              onChanged:
                  _busy ? null : (v) => setState(() => _download = v ?? false),
              title: Text('Baixar as $_missing que faltam no servidor'),
              subtitle:
                  const Text('Pelo SoulSync; aparecem apagadas até chegar'),
            ),
          CheckboxListTile(
            value: _create,
            onChanged:
                _busy ? null : (v) => setState(() => _create = v ?? false),
            title: const Text('Criar playlist no Jellyfin'),
            subtitle: Text(_missing == 0
                ? 'Todas as músicas já estão no servidor'
                : _download
                    ? 'Com as $_have que já existem; as outras entram ao chegar'
                    : 'Só com as $_have que já existem'),
          ),
          if (_create) _nameField(),
        ],
      ]);

  Widget _nameField() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: TextField(
          controller: _nameCtl,
          enabled: !_busy,
          onChanged: (_) => setState(() {}),
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
          decoration: const InputDecoration(labelText: 'Nome da playlist'),
        ),
      );
}

class _Note extends StatelessWidget {
  final String text;
  const _Note(this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(16),
        child:
            Text(text, style: const TextStyle(color: AppColors.textSecondary)),
      );
}
