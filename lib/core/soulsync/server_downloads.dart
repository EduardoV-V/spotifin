import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../jellyfin/jellyfin_client.dart';
import '../jellyfin/models.dart';
import '../log/app_log.dart';
import '../playlists/playlists_service.dart';
import 'soulsync.dart';

enum ServerDlState { requesting, searching, downloading, importing, done, failed }

/// Um pedido de download no servidor (SoulSync) e, opcionalmente, a playlist
/// onde a faixa deve entrar quando chegar ao Jellyfin.
class ServerDownload {
  final RemoteTrack track;
  String? requestId;
  ServerDlState state;
  String? error;
  final String? playlistId;
  final String? playlistName;
  final DateTime created;
  DateTime? doneAt;
  String? jellyfinId;

  ServerDownload(this.track,
      {this.requestId,
      this.state = ServerDlState.requesting,
      this.playlistId,
      this.playlistName,
      DateTime? created})
      : created = created ?? DateTime.now();

  bool get active => state != ServerDlState.done && state != ServerDlState.failed;

  String get label => switch (state) {
        ServerDlState.requesting => 'Enviando pedido…',
        ServerDlState.searching => error == null
            ? 'Na fila do SoulSync…'
            : 'Tentando de novo: ${shortReason(error!)}',
        ServerDlState.downloading => 'Baixando no servidor…',
        ServerDlState.importing => 'Na biblioteca; aguardando o Jellyfin…',
        ServerDlState.done => playlistName == null
            ? 'No servidor'
            : 'No servidor • adicionada a "$playlistName"',
        ServerDlState.failed => error ?? 'Falhou',
      };

  Map<String, dynamic> toJson() => {
        't': track.toJson(),
        'r': requestId,
        's': state.index,
        'e': error,
        'p': playlistId,
        'pn': playlistName,
        'c': created.millisecondsSinceEpoch,
        'd': doneAt?.millisecondsSinceEpoch,
        'j': jellyfinId,
      };

  factory ServerDownload.fromJson(Map<String, dynamic> j) {
    final d = ServerDownload(
      RemoteTrack.fromJson((j['t'] as Map).cast<String, dynamic>()),
      requestId: j['r'] as String?,
      state: ServerDlState.values[(j['s'] as int?) ?? 0],
      playlistId: j['p'] as String?,
      playlistName: j['pn'] as String?,
      created: DateTime.fromMillisecondsSinceEpoch((j['c'] as int?) ?? 0),
    );
    d.error = j['e'] as String?;
    d.jellyfinId = j['j'] as String?;
    final done = j['d'] as int?;
    if (done != null) d.doneAt = DateTime.fromMillisecondsSinceEpoch(done);
    return d;
  }
}

/// Motivo de falha do SoulSync em poucas palavras.
String shortReason(String r) {
  final l = r.toLowerCase();
  if (l.contains('duration mismatch') || l.contains('truncated')) {
    return 'o arquivo encontrado estava incompleto (duração errada)';
  }
  if (l.contains('quarantin')) return 'o arquivo encontrado foi descartado';
  if (l.contains('no sources') || l.contains('no match') || l.contains('not found')) {
    return 'nenhuma fonte encontrada no Soulseek';
  }
  final cut = r.indexOf(RegExp(r'[(.]'));
  return cut > 0 ? r.substring(0, cut).trim() : r;
}

/// Fila de downloads no servidor. Otimista: o item aparece na hora.
///
/// O trabalho é do SoulSync: a faixa vai para a wishlist dele, que baixa,
/// etiqueta, arquiva na biblioteca e pede ao Jellyfin para escanear. O app só
/// acompanha (wishlist → transferência → biblioteca do SoulSync → Jellyfin) e,
/// quando a faixa aparece no Jellyfin, a insere na playlist pedida.
/// Persistida (continua depois de fechar o app).
class ServerDownloads extends ChangeNotifier {
  ServerDownloads(this._client, this._playlists) {
    instance = this;
  }

  /// Criado no main (um por app).
  static late ServerDownloads instance;

  final JellyfinClient _client;
  final PlaylistsService _playlists;
  final items = <ServerDownload>[];
  void Function(String msg)? onNotice;

  static const _pref = 'server_downloads_v1';
  static const _importWindow = Duration(minutes: 45);
  /// O SoulSync agenda o scan do Jellyfin sozinho; só insiste depois disso.
  static const _scanNudge = Duration(minutes: 10);
  Timer? _timer;
  bool _ticking = false;
  DateTime _lastScan = DateTime(0);
  /// Rodadas seguidas em que a faixa não estava nem na wishlist nem na
  /// biblioteca do SoulSync (não persistido).
  final _missing = <ServerDownload, int>{};

  SoulSync get _ss => SoulSync.instance;

  Future<void> init() async {
    final raw = (await SharedPreferences.getInstance()).getString(_pref);
    if (raw != null) {
      try {
        for (final j in (jsonDecode(raw) as List)) {
          items.add(ServerDownload.fromJson((j as Map).cast<String, dynamic>()));
        }
      } catch (_) {}
    }
    // Histórico de concluídos só por 7 dias.
    items.removeWhere((d) =>
        !d.active &&
        DateTime.now().difference(d.doneAt ?? d.created).inDays > 7);
    _schedule();
  }

  /// Estado da faixa, se ela já foi pedida (para mostrar na lista).
  ServerDownload? forTrack(RemoteTrack t) {
    for (final d in items.reversed) {
      if (TrackMatcher.key(d.track) == TrackMatcher.key(t)) {
        return d;
      }
    }
    return null;
  }

  /// Faixas pedidas para uma playlist que ainda não entraram nela (aparecem
  /// apagadas no fim da playlist, inclusive as que falharam, para o usuário
  /// tentar de novo ou desistir).
  List<ServerDownload> pendingFor(String playlistId) => [
        for (final d in items)
          if (d.playlistId == playlistId && d.state != ServerDlState.done) d
      ];

  int get activeCount => items.where((d) => d.active).length;

  /// Pede o download. Se [playlistId] vier, a faixa entra na playlist quando
  /// chegar ao servidor.
  Future<void> request(RemoteTrack t,
      {String? playlistId, String? playlistName}) async {
    final existing = forTrack(t);
    if (existing != null && existing.active && playlistId == null) return;
    final d = ServerDownload(t, playlistId: playlistId, playlistName: playlistName);
    items.add(d);
    _changed();
    try {
      final started = await _ss.queueDownload(t);
      // 'wishlist': falta disparar o lote (havia outro rodando).
      d.requestId = started ? 'started' : 'wishlist';
      d.state = ServerDlState.searching;
    } catch (e) {
      d.state = ServerDlState.failed;
      d.error = 'Pedido recusado: $e';
      onNotice?.call('Não foi possível pedir "${t.title}": $e');
    }
    _changed();
    _schedule();
  }

  /// Já está na wishlist e falhou uma vez: pede ao SoulSync para tentar agora.
  Future<void> retryNow(ServerDownload d) async {
    d.error = null;
    _changed();
    try {
      d.requestId = await _ss.startWishlist([d.track.id]) ? 'started' : 'wishlist';
    } catch (e) {
      onNotice?.call('Não foi possível pedir de novo: $e');
    }
    _schedule();
  }

  void retry(ServerDownload d) {
    items.remove(d);
    request(d.track, playlistId: d.playlistId, playlistName: d.playlistName);
  }

  void remove(ServerDownload d) {
    items.remove(d);
    _changed();
  }

  void clearFinished() {
    items.removeWhere((d) => !d.active);
    _changed();
  }

  void _changed() {
    notifyListeners();
    SharedPreferences.getInstance().then((sp) => sp.setString(
        _pref, jsonEncode([for (final d in items) d.toJson()])));
  }

  void _schedule() {
    if (activeCount == 0) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(const Duration(seconds: 6), (_) => _tick());
  }

  Future<void> _tick() async {
    if (_ticking || !_ss.configured) return;
    _ticking = true;
    try {
      final act = List.of(items.where((d) => d.active));
      // Uma leitura da wishlist e das transferências por rodada, para todos.
      Map<String, ({String? reason, int retries})>? wl;
      String? tr;
      if (act.any((d) => d.state != ServerDlState.importing)) {
        try {
          wl = await _ss.wishlist();
          tr = await _ss.transfers();
        } catch (_) {
          return; // SoulSync fora do ar: tenta na próxima rodada
        }
      }
      // Na wishlist, mas o lote não começou (havia outro rodando): dispara
      // todas juntas num lote só.
      final waiting = [
        for (final d in act)
          if (d.requestId == 'wishlist' && (wl?.containsKey(d.track.id) ?? false)) d
      ];
      if (waiting.isNotEmpty) {
        try {
          if (await _ss.startWishlist([for (final d in waiting) d.track.id])) {
            for (final d in waiting) {
              d.requestId = 'started';
            }
          }
        } catch (_) {}
      }
      for (final d in act) {
        await _step(d, wl, tr);
      }
    } finally {
      _ticking = false;
      _schedule();
    }
  }

  Future<void> _step(ServerDownload d,
      Map<String, ({String? reason, int retries})>? wl, String? tr) async {
    final before = d.state;
    final beforeErr = d.error;
    if (d.state == ServerDlState.importing) {
      await _findInLibrary(d);
    } else if (wl != null) {
      final w = wl[d.track.id];
      if (w != null) {
        _missing.remove(d);
        final t = TrackMatcher.fold(d.track.title);
        d.state = tr != null && t.isNotEmpty && tr.contains(t)
            ? ServerDlState.downloading
            : ServerDlState.searching;
        // Falhou uma vez: o SoulSync tenta de novo sozinho; só mostra o motivo.
        d.error = w.retries > 0 ? w.reason : null;
      } else {
        // Saiu da wishlist: ou foi arquivada na biblioteca, ou alguém a tirou.
        var filed = false;
        try {
          filed = await _ss.inLibrary(d.track);
        } catch (_) {
          return;
        }
        if (filed) {
          _missing.remove(d);
          d.state = ServerDlState.importing;
          d.error = null;
          d.doneAt = DateTime.now();
          await _findInLibrary(d);
        } else if ((_missing[d] = (_missing[d] ?? 0) + 1) >= 15) {
          _missing.remove(d);
          d.state = ServerDlState.failed;
          d.error = 'Saiu da wishlist do SoulSync sem ser baixada';
        }
      }
    }
    if (d.state == ServerDlState.failed && before != ServerDlState.failed) {
      onNotice?.call('"${d.track.title}": ${d.error}');
    }
    if (before != d.state || beforeErr != d.error) _changed();
  }

  /// O SoulSync pede o scan ao Jellyfin depois de arquivar a faixa. Se ela
  /// demorar a aparecer, pede de novo por ele; o Jellyfin direto (chave de
  /// API nas configurações) só se o SoulSync recusar.
  Future<void> _nudgeScan() async {
    if (DateTime.now().difference(_lastScan) < _scanNudge) return;
    _lastScan = DateTime.now();
    try {
      await _ss.requestScan('Spotifin: download aguardando o Jellyfin');
      AppLog.info('soulsync: scan do servidor de mídia pedido');
    } catch (e) {
      final r = await _client.refreshLibrary();
      AppLog.info('soulsync: scan recusado ($e); Jellyfin direto: ${r ?? 'ok'}');
    }
  }

  Future<void> _findInLibrary(ServerDownload d) async {
    Track? hit;
    try {
      final l = await _client.searchTracks(TrackMatcher.bare(d.track.title), limit: 60);
      hit = TrackMatcher.find(d.track, l);
    } catch (_) {}
    if (hit == null) {
      final since = DateTime.now().difference(d.doneAt ?? d.created);
      if (since > _importWindow) {
        d.state = ServerDlState.failed;
        d.error = 'Está na biblioteca do SoulSync, mas não apareceu no '
            'Jellyfin (confira se a pasta dele está na biblioteca do Jellyfin)';
      } else if (since >= _scanNudge) {
        await _nudgeScan();
      }
      return;
    }
    d.jellyfinId = hit.id;
    if (d.playlistId != null) {
      final err = await _playlists.add(d.playlistId!, [hit]);
      if (err != null) {
        AppLog.info('soulsync: falha ao adicionar à playlist: $err');
      }
    }
    d.state = ServerDlState.done;
    d.doneAt = DateTime.now();
    onNotice?.call(d.playlistName == null
        ? '"${d.track.title}" chegou ao servidor'
        : '"${d.track.title}" chegou e entrou em "${d.playlistName}"');
  }
}
