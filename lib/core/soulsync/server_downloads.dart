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
        ServerDlState.searching => 'Procurando no Soulseek…',
        ServerDlState.downloading => 'Baixando no servidor…',
        ServerDlState.importing => 'Aguardando o Jellyfin…',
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

/// Fila de downloads no servidor. Otimista: o item aparece na hora; o app
/// acompanha o SoulSync e, quando a faixa aparece no Jellyfin, a insere na
/// playlist pedida. Persistida (continua depois de fechar o app).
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
  Timer? _timer;
  bool _ticking = false;
  DateTime _lastScan = DateTime(0);
  String? _lastScanResult = '';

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
      if (TrackMatcher.title(d.track.title) == TrackMatcher.title(t.title) &&
          TrackMatcher.artist(d.track.artist) == TrackMatcher.artist(t.artist)) {
        return d;
      }
    }
    return null;
  }

  /// Faixas pendentes de uma playlist (aparecem como "baixando…" nela).
  List<ServerDownload> pendingFor(String playlistId) =>
      [for (final d in items) if (d.playlistId == playlistId && d.active) d];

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
      d.requestId = await _ss.request(t);
      d.state = ServerDlState.searching;
    } catch (e) {
      d.state = ServerDlState.failed;
      d.error = 'Pedido recusado: $e';
      onNotice?.call('Não foi possível pedir "${t.title}": $e');
    }
    _changed();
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
      for (final d in List.of(items.where((d) => d.active))) {
        await _step(d);
      }
    } finally {
      _ticking = false;
      _schedule();
    }
  }

  Future<void> _step(ServerDownload d) async {
    final before = d.state;
    if (d.state == ServerDlState.importing) {
      // Repete o pedido de varredura (limitado a 1 a cada 2 min) até a faixa
      // aparecer: um scan que começou antes do arquivo chegar não a vê.
      await _maybeScan();
      await _findInLibrary(d);
    } else if (d.requestId != null) {
      try {
        final (st, err) = await _ss.requestStatus(d.requestId!);
        switch (st) {
          case RequestState.queued:
          case RequestState.searching:
            d.state = ServerDlState.searching;
          case RequestState.downloading:
            d.state = ServerDlState.downloading;
          case RequestState.completed:
            d.state = ServerDlState.importing;
            d.doneAt = DateTime.now();
            await _maybeScan();
          case RequestState.notFound:
            d.state = ServerDlState.failed;
            d.error = 'Não encontrada no Soulseek';
          case RequestState.failed:
            d.state = ServerDlState.failed;
            d.error = err ?? 'Download falhou no servidor';
        }
      } on SoulSyncException catch (e) {
        // O SoulSync esquece pedidos antigos (404 depois de reiniciar):
        // segue procurando a faixa no Jellyfin por um tempo.
        if ('$e'.contains('404')) {
          d.state = ServerDlState.importing;
          d.doneAt ??= DateTime.now();
        }
      }
    }
    if (d.state == ServerDlState.failed && before != ServerDlState.failed) {
      onNotice?.call('"${d.track.title}": ${d.error}');
    }
    if (before != d.state) _changed();
  }

  /// O Jellyfin só vê o arquivo depois de escanear a pasta.
  Future<void> _maybeScan() async {
    if (DateTime.now().difference(_lastScan).inMinutes < 2) return;
    _lastScan = DateTime.now();
    final r = await _client.refreshLibrary();
    if (r != _lastScanResult) {
      _lastScanResult = r;
      AppLog.info(r == null
          ? 'jellyfin: varredura da biblioteca pedida'
          : 'jellyfin: varredura recusada ($r)');
    }
  }

  Future<void> _findInLibrary(ServerDownload d) async {
    Track? hit;
    try {
      final l = await _client.searchTracks(d.track.title, limit: 40);
      hit = TrackMatcher.find(d.track, l);
    } catch (_) {}
    if (hit == null) {
      final since = DateTime.now().difference(d.doneAt ?? d.created);
      if (since > _importWindow) {
        d.state = ServerDlState.failed;
        d.error = 'Baixada, mas não apareceu no Jellyfin '
            '(confira se a pasta do SoulSync está na biblioteca)';
      } else if (since.inMinutes >= 3) {
        await _maybeScan();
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
