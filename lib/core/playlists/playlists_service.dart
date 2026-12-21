import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../jellyfin/jellyfin_client.dart';
import '../jellyfin/models.dart';
import '../net/connectivity_service.dart';
import '../sync/outbox.dart';

class PlaylistsService extends ChangeNotifier {
  PlaylistsService(this._client, {OutboxService? outbox, ConnectivityService? conn})
      : _outbox = outbox,
        _conn = conn {
    // Inclui as operações otimistas em andamento, não só a fila offline.
    _client.playlistPending = pendingFor;
  }

  final JellyfinClient _client;
  final OutboxService? _outbox;
  final ConnectivityService? _conn;
  List<PlaylistInfo> _lists = [];
  String? _uid;
  bool _busy = false;
  Timer? _debounce;

  List<PlaylistInfo> get playlists => List.unmodifiable(_lists);
  String get _key => 'playlists_$_uid';

  Future<void> switchUser() async {
    _debounce?.cancel();
    _uid = _client.session?.userId;
    _lists = [];
    if (_uid != null) {
      try {
        final raw = (await SharedPreferences.getInstance()).getString(_key);
        if (raw != null) {
          _lists = (jsonDecode(raw) as List)
              .map((e) => PlaylistInfo.fromStored(e as Map<String, dynamic>))
              .toList();
        }
      } catch (_) {}
    }
    notifyListeners();
    unawaited(refresh());
  }

  /// Operação feita offline e recusada depois pelo servidor: volta a
  /// playlist (lista e faixas em cache) ao que está no servidor.
  Future<void> undoRejected(String type, String? playlistId) async {
    if (playlistId != null && !playlistId.startsWith('local-')) {
      try {
        await _client.playlistTracks(playlistId);
      } catch (_) {}
    }
    await refresh();
    notifyListeners();
    onError?.call(type == 'pl_create'
        ? 'O servidor recusou criar a playlist; ela foi removida.'
        : 'O servidor recusou uma alteração feita offline; ela foi desfeita.');
  }

  void scheduleRefresh() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 1), refresh);
  }

  Future<void> refresh() async {
    if (_client.session == null || _uid != _client.session!.userId || _busy) {
      return;
    }
    _busy = true;
    try {
      if (_outbox != null && _outbox.pending > 0 && _online) {
        await _outbox.flush();
      }
      final remote = await _client.playlists();
      // Playlists criadas offline e ainda não enviadas continuam na lista.
      _lists = [
        ...remote,
        ...?_outbox?.pendingCreates(),
        // Criadas agora há pouco, ainda aguardando o servidor.
        ..._lists.where((p) => p.id.startsWith('pending-')),
      ];
      notifyListeners();
      await _saveLists();
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  bool get _online => _conn == null || _conn.online;

  Future<void> _saveLists() async {
    try {
      (await SharedPreferences.getInstance()).setString(
          _key, jsonEncode(_lists.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }

  /// Operações otimistas ainda sendo confirmadas no servidor, por playlist.
  final _inflight = <String, int>{};
  final _chains = <String, Future<void>>{};

  /// Erro de uma operação otimista que o servidor recusou (já desfeita
  /// localmente). Ligado a um SnackBar global em main.dart.
  void Function(String message)? onError;

  /// Há alteração local desta playlist ainda não confirmada pelo servidor
  /// (em andamento ou na fila offline): o cache local é a verdade.
  bool pendingFor(String pid) =>
      (_inflight[pid] ?? 0) > 0 || (_outbox?.hasPendingFor(pid) ?? false);

  /// Executa [op] no servidor; sem conexão (ou falha de rede) aplica [local]
  /// no cache, enfileira [type]/[data] no outbox e devolve null (sucesso).
  ///
  /// Com [optimistic], a mudança local é aplicada e a função retorna NA HORA;
  /// o envio ao servidor continua em segundo plano (em ordem, por playlist) e,
  /// se for recusado, a mudança é desfeita e [onError] avisa.
  Future<String?> _run(
    Future<void> Function() op,
    String type,
    Map<String, dynamic> data,
    Future<void> Function() local, {
    bool optimistic = false,
    bool needsCache = false,
  }) async {
    final pid = data['pid'] as String?;
    if (pid != null && pid.startsWith('pending-')) {
      return 'A playlist ainda está sendo criada. Tente de novo em instantes.';
    }
    final queued = _outbox != null &&
        pid != null &&
        (pid.startsWith('local-') || _outbox.hasPendingFor(pid));
    if ((_online || _outbox == null) && !queued) {
      final prevLists = _lists;
      final prevTracks =
          (optimistic && pid != null) ? await _client.cachedPlaylistTracks(pid) : null;
      final doOpt = optimistic && (!needsCache || prevTracks != null);
      if (doOpt) {
        await local();
        if (pid != null) _inflight[pid] = (_inflight[pid] ?? 0) + 1;
        notifyListeners();
      }
      Future<void> undo() async {
        if (!doOpt) return;
        _lists = prevLists;
        if (pid != null && prevTracks != null) {
          await _client.putPlaylistTracks(pid, prevTracks);
        }
        await _saveLists();
        notifyListeners();
      }

      Future<String?> commit() async {
        try {
          await op();
          return null;
        } on JellyfinException catch (e) {
          await undo();
          return e.message;
        } catch (e) {
          if (_outbox == null || !JellyfinClient.isNetworkError(e)) {
            await undo();
            return 'Sem conexão com o servidor.';
          }
          if (doOpt) {
            // Caiu a rede no meio: mantém a mudança local e reenvia depois.
            await _outbox.enqueue(type, data);
            return null;
          }
          await local();
          await _outbox.enqueue(type, data);
          return null;
        }
      }

      if (!doOpt) {
        final err = await commit();
        if (err == null) await refresh();
        notifyListeners();
        return err;
      }

      final key = pid ?? '';
      final prev = _chains[key] ?? Future<void>.value();
      final done = prev.then((_) async {
        final err = await commit();
        if (pid != null) {
          final n = (_inflight[pid] ?? 1) - 1;
          n <= 0 ? _inflight.remove(pid) : _inflight[pid] = n;
        }
        if (err != null) {
          onError?.call(err);
        } else if (pid != null && !pendingFor(pid)) {
          // Atualiza o cache com o estado real (ids de entrada novos etc.).
          try {
            await _client.playlistTracks(pid);
          } catch (_) {}
        }
        notifyListeners();
        scheduleRefresh();
      });
      _chains[key] = done;
      unawaited(done.whenComplete(() {
        if (identical(_chains[key], done)) _chains.remove(key);
      }));
      return null;
    }
    await local();
    await _outbox.enqueue(type, data);
    notifyListeners();
    if (_online) unawaited(_outbox.flush().then((_) => refresh()));
    return null;
  }

  Future<List<Track>> _cached(String pid) async =>
      (await _client.cachedPlaylistTracks(pid)) ?? <Track>[];

  void _setCount(String pid, int count) {
    _lists = [
      for (final p in _lists)
        p.id == pid ? PlaylistInfo(p.id, p.name, count) : p
    ];
  }

  /// Cria já no servidor e devolve o id real (importação: as faixas que
  /// ainda vão chegar precisam do id para entrar na playlist depois).
  Future<String> createOnServer(String name, List<Track> tracks) async {
    final id = await _client.createPlaylist(
        name.trim(), [for (final t in tracks) t.id]);
    await refresh();
    return id;
  }

  Future<String?> create(String name, List<Track> tracks) async {
    final n = name.trim();
    final ids = tracks.map((t) => t.id).toList();
    if (_online || _outbox == null) {
      // Otimista: a playlist aparece na hora (id temporário) e é trocada pela
      // real quando o servidor responder.
      final temp = 'pending-${DateTime.now().microsecondsSinceEpoch}';
      _lists = [..._lists, PlaylistInfo(temp, n, tracks.length)];
      await _client.putPlaylistTracks(temp, tracks);
      notifyListeners();
      void dropTemp() {
        _lists = _lists.where((p) => p.id != temp).toList();
      }

      unawaited(() async {
        try {
          await _client.createPlaylist(n, ids);
          dropTemp();
          await refresh();
        } on JellyfinException catch (e) {
          dropTemp();
          onError?.call('Não foi possível criar "$n": ${e.message}');
        } catch (e) {
          dropTemp();
          if (_outbox != null && JellyfinClient.isNetworkError(e)) {
            // Sem rede no meio do caminho: cria pela fila offline.
            final t2 = 'local-${DateTime.now().millisecondsSinceEpoch}';
            _lists = [..._lists, PlaylistInfo(t2, n, tracks.length)];
            await _saveLists();
            await _client.putPlaylistTracks(t2, tracks);
            await _outbox.enqueue(
                'pl_create', {'tempId': t2, 'name': n, 'trackIds': ids});
          } else {
            onError?.call('Não foi possível criar "$n".');
          }
        }
        notifyListeners();
      }());
      return null;
    }
    final temp = 'local-${DateTime.now().millisecondsSinceEpoch}';
    _lists = [..._lists, PlaylistInfo(temp, n, tracks.length)];
    await _saveLists();
    await _client.putPlaylistTracks(temp, tracks);
    await _outbox
        .enqueue('pl_create', {'tempId': temp, 'name': n, 'trackIds': ids});
    notifyListeners();
    return null;
  }

  Future<String?> add(String playlistId, List<Track> tracks) => _run(
        () => _client.addToPlaylist(playlistId, tracks.map((t) => t.id).toList()),
        'pl_add',
        {'pid': playlistId, 'trackIds': tracks.map((t) => t.id).toList()},
        () async {
          final cur = await _cached(playlistId);
          final next = [...cur, ...tracks];
          await _client.putPlaylistTracks(playlistId, next);
          _setCount(playlistId, next.length);
          await _saveLists();
        },
        optimistic: true,
        needsCache: true,
      );

  /// Alguns servidores Jellyfin apagam todas as cópias de uma faixa repetida;
  /// aqui as cópias que sobraram são recolocadas nas posições originais.
  Future<void> _removeKeepingDuplicates(String pid, Track t) async {
    List<Track>? before;
    try {
      before = await _client.playlistTracksRemote(pid);
    } catch (_) {}
    var id = t.playlistItemId;
    id ??= before
        ?.where((x) => Track.key(x.id) == Track.key(t.id))
        .firstOrNull
        ?.playlistItemId;
    if (id == null) return;
    await _client.removeFromPlaylist(pid, [id]);
    if (before == null) return;
    final idx = before.indexWhere((x) => x.playlistItemId == id);
    if (idx < 0) return;
    final key = Track.key(before[idx].id);
    final rest = [...before]..removeAt(idx);
    final pos = <int>[
      for (var i = 0; i < rest.length; i++)
        if (Track.key(rest[i].id) == key) i
    ];
    if (pos.isEmpty) return;
    final after = await _client.playlistTracksRemote(pid);
    if (after.any((x) => Track.key(x.id) == key)) return;
    await _client.addToPlaylist(pid, List.filled(pos.length, before[idx].id));
    final now = await _client.playlistTracksRemote(pid);
    if (now.length < pos.length) return;
    final fresh = now.sublist(now.length - pos.length);
    for (var i = 0; i < pos.length; i++) {
      final e = fresh[i].playlistItemId;
      if (e != null) await _client.movePlaylistItem(pid, e, pos[i]);
    }
  }

  Future<String?> removeEntry(String playlistId, Track t) => _run(
        () => _removeKeepingDuplicates(playlistId, t),
        'pl_remove',
        {'pid': playlistId, 'itemId': t.playlistItemId, 'trackId': t.id},
        () async {
          final cur = await _cached(playlistId);
          final next = [
            for (final x in cur)
              if (!(t.playlistItemId != null
                  ? x.playlistItemId == t.playlistItemId
                  : x.id == t.id))
                x
          ];
          await _client.putPlaylistTracks(playlistId, next);
          _setCount(playlistId, next.length);
          await _saveLists();
        },
        optimistic: true,
        needsCache: true,
      );

  Future<String?> move(String playlistId, Track t, int index) => _run(
        () => _client.movePlaylistItem(playlistId, t.playlistItemId!, index),
        'pl_move',
        {
          'pid': playlistId,
          'itemId': t.playlistItemId,
          'trackId': t.id,
          'index': index
        },
        () async {
          final cur = await _cached(playlistId);
          final i = cur.indexWhere((x) => t.playlistItemId != null
              ? x.playlistItemId == t.playlistItemId
              : x.id == t.id);
          if (i < 0) return;
          final item = cur.removeAt(i);
          cur.insert(index.clamp(0, cur.length), item);
          await _client.putPlaylistTracks(playlistId, cur);
        },
        optimistic: true,
        needsCache: true,
      );

  Future<String?> rename(String playlistId, String name) => _run(
        () => _client.renamePlaylist(playlistId, name.trim()),
        'pl_rename',
        {'pid': playlistId, 'name': name.trim()},
        () async {
          _lists = [
            for (final p in _lists)
              p.id == playlistId ? PlaylistInfo(p.id, name.trim(), p.count) : p
          ];
          await _saveLists();
        },
        optimistic: true,
      );

  Future<String?> delete(String playlistId) => _run(
        () => _client.deletePlaylist(playlistId),
        'pl_delete',
        {'pid': playlistId},
        () async {
          _lists = _lists.where((p) => p.id != playlistId).toList();
          await _saveLists();
        },
        optimistic: true,
      );
}
