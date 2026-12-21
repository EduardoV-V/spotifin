import 'package:flutter/material.dart';

import '../../app/app_scope.dart';
import '../../app/theme.dart';
import '../../core/jellyfin/jellyfin_client.dart';
import '../../core/jellyfin/models.dart';
import '../../widgets/cover.dart';
import '../../widgets/smooth_scroll.dart';
import '../../widgets/track_tile.dart';
import '../../widgets/fast_scroller.dart';

/// Todas as músicas do servidor, em lista ou ícones; carrega por páginas.
class MusicBrowser extends StatefulWidget {
  const MusicBrowser({super.key});
  @override
  State<MusicBrowser> createState() => _MusicBrowserState();
}

class _MusicBrowserState extends State<MusicBrowser> {
  final _items = <Track>[];
  int _total = 1;
  bool _busy = false;
  bool _loaded = false;
  String? _error;
  bool _grid = false;
  bool _init = false;
  late final AppScope _scope;
  final _scroll = SmoothScrollController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_init) return;
    _init = true;
    _scope = AppScope.of(context);
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 800) _more();
    });
    _scope.conn.addListener(_onConn);
    _more();
  }

  /// Mostrando só o que está no aparelho (sem servidor).
  bool _localOnly = false;

  /// A conexão voltou: troca o erro/lista local pela lista do servidor.
  void _onConn() {
    if (!mounted || !_scope.conn.online) return;
    if (_error != null || _localOnly) {
      _items.clear();
      _localOnly = false;
      _retry();
    }
  }

  @override
  void dispose() {
    _scope.conn.removeListener(_onConn);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _more() async {
    if (_busy || _items.length >= _total) return;
    _busy = true;
    try {
      final p = await _scope.client
          .getTracks(startIndex: _items.length, limit: 200);
      if (!mounted) return;
      setState(() {
        _items.addAll(p.items);
        _total = p.total;
        _loaded = true;
        _error = null;
      });
    } catch (e) {
      // Antes o erro era engolido e o carregamento girava para sempre.
      if (_items.isEmpty) {
        final net = JellyfinClient.isNetworkError(e) ||
            _scope.client.offlineForced;
        // Sem servidor: mostra o que é tocável neste aparelho.
        final local = net ? _scope.downloads.completedTracks : const <Track>[];
        if (local.isNotEmpty) {
          _items.addAll(local);
          _localOnly = true;
        } else {
          _error = net
              ? 'Sem conexão com o servidor.'
              : 'Não foi possível carregar as músicas.\n$e';
        }
      }
      _total = _items.length;
      _loaded = true;
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  void _retry() {
    setState(() {
      _error = null;
      _loaded = false;
      _total = 1;
    });
    _more();
  }

  Widget _empty() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(_error != null ? Icons.cloud_off : Icons.library_music_outlined,
                size: 48, color: AppColors.textSecondary),
            const SizedBox(height: 12),
            Text(
                _error ??
                    'Nenhuma música visível para este usuário.\n'
                        'Verifique no Jellyfin se ele tem acesso à biblioteca de músicas.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.textSecondary)),
            const SizedBox(height: 16),
            OutlinedButton(
                onPressed: _retry, child: const Text('Tentar de novo')),
          ]),
        ),
      );

  void _play(int i) => _scope.player.playQueue(List.of(_items), i);

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Text('${_total > 1 || _items.isNotEmpty ? _total : 0} músicas',
              style: const TextStyle(
                  fontSize: 14, color: AppColors.textSecondary)),
          const Spacer(),
          IconButton(
            tooltip: 'Lista',
            color: _grid ? AppColors.textSecondary : AppColors.accent,
            icon: const Icon(Icons.format_list_bulleted),
            onPressed: () => setState(() => _grid = false),
          ),
          IconButton(
            tooltip: 'Ícones',
            color: _grid ? AppColors.accent : AppColors.textSecondary,
            icon: const Icon(Icons.grid_view),
            onPressed: () => setState(() => _grid = true),
          ),
        ]),
      ),
      Expanded(
        child: _items.isEmpty
            ? (_loaded ? _empty() : const Center(child: CircularProgressIndicator()))
            : FastScroller(
                controller: _scroll,
                bottomInset: bottomReserve(context),
                child: _grid
                ? GridView.builder(
                    controller: _scroll,
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 180,
                        mainAxisExtent: 236,
                        crossAxisSpacing: 16,
                        mainAxisSpacing: 8),
                    itemCount: _items.length,
                    itemBuilder: (_, i) {
                      final t = _items[i];
                      return InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: () => _play(i),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              AspectRatio(
                                  aspectRatio: 1, child: Cover(track: t)),
                              const SizedBox(height: 8),
                              Text(t.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14)),
                              Text(t.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.textSecondary)),
                            ]),
                      );
                    },
                  )
                : ListView.builder(
                    controller: _scroll,
                    itemCount: _items.length,
                    itemBuilder: (_, i) =>
                        TrackTile(track: _items[i], onTap: () => _play(i)),
                  )),
      ),
    ]);
  }
}
