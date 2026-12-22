import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../jellyfin/models.dart';
import '../log/app_log.dart';
import '../net/net_policy.dart';
import '../storage/session_store.dart';

/// Faixa vinda do SoulSync (catálogo externo: Deezer/iTunes/Spotify), que
/// pode ou não existir no Jellyfin.
class RemoteTrack {
  final String id;
  final String title;
  final String artist;
  final String album;
  final Duration? duration;
  final String? image;
  final int popularity;

  const RemoteTrack({
    required this.id,
    required this.title,
    required this.artist,
    this.album = '',
    this.duration,
    this.image,
    this.popularity = 0,
  });

  /// `POST /api/v1/search/tracks`
  factory RemoteTrack.fromSearch(Map<String, dynamic> j) {
    final artists = (j['artists'] as List?)?.cast<Object?>() ?? const [];
    final ms = (j['duration_ms'] as num?)?.toInt();
    return RemoteTrack(
      id: '${j['id'] ?? ''}',
      title: (j['name'] ?? j['title'] ?? '') as String,
      artist: artists.isNotEmpty
          ? artists.map((a) => '$a').join(', ')
          : (j['artist'] ?? '') as String,
      album: (j['album'] ?? '') as String,
      duration: ms == null || ms <= 0 ? null : Duration(milliseconds: ms),
      image: j['image_url'] as String? ?? j['image'] as String?,
      popularity: (j['popularity'] as num?)?.toInt() ?? 0,
    );
  }

  /// Item de mix (`/api/player/discover-playlists/<key>`) ou de paradas.
  factory RemoteTrack.fromSong(Map<String, dynamic> j, {String? base}) {
    final ms = (j['duration_ms'] as num?)?.toInt();
    var img = (j['image_url'] ?? j['image']) as String?;
    if (img != null && img.startsWith('/') && base != null) img = '$base$img';
    return RemoteTrack(
      id: '${j['track_id'] ?? j['deezer_id'] ?? j['id'] ?? ''}',
      title: (j['title'] ?? '') as String,
      artist: (j['artist'] ?? '') as String,
      album: (j['album'] ?? '') as String,
      duration: ms == null || ms <= 0 ? null : Duration(milliseconds: ms),
      image: img,
    );
  }

  String get query => '$artist - $title';

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'album': album,
        'ms': duration?.inMilliseconds,
        'image': image,
      };

  factory RemoteTrack.fromJson(Map<String, dynamic> j) => RemoteTrack(
        id: '${j['id'] ?? ''}',
        title: (j['title'] ?? '') as String,
        artist: (j['artist'] ?? '') as String,
        album: (j['album'] ?? '') as String,
        duration: j['ms'] == null
            ? null
            : Duration(milliseconds: (j['ms'] as num).toInt()),
        image: j['image'] as String?,
      );
}

class RemoteArtist {
  final String id;
  final String name;
  final String? image;
  final int followers;
  const RemoteArtist(this.id, this.name, this.image, this.followers);
}

/// Mix pronto do SoulSync (Daily Mix, Flow, On Repeat…).
class SoulMix {
  final String key;
  final String name;
  final String blurb;
  final String section;
  final String sectionLabel;
  final List<String> covers;
  final int count;
  const SoulMix(this.key, this.name, this.blurb, this.section,
      this.sectionLabel, this.covers, this.count);
}

class SoulSyncException implements Exception {
  final String message;
  SoulSyncException(this.message);
  @override
  String toString() => message;
}

/// Compara faixas externas com as do Jellyfin.
class TrackMatcher {
  static String fold(String s) {
    const from = 'áàâãäéèêëíìîïóòôõöúùûüçñ';
    const to = 'aaaaaeeeeiiiiooooouuuucn';
    var r = s.toLowerCase();
    for (var i = 0; i < from.length; i++) {
      r = r.replaceAll(from[i], to[i]);
    }
    return r;
  }

  /// Título sem versões/remasters/participações: "Hips Don't Lie (feat. X)
  /// - Remastered 2009" → "hips dont lie".
  static String title(String t) => fold(t)
      .replaceAll(RegExp(r'\(.*?\)|\[.*?\]'), ' ')
      .replaceAll(RegExp(r'\s-\s.*$'), ' ')
      .replaceAll(RegExp(r'\b(feat|ft)\b.*$'), ' ')
      .replaceAll(RegExp(r'[^a-z0-9]'), '');

  /// Artista principal normalizado (sem "The", sem participações).
  static String artist(String a) {
    final first = a
        .split(RegExp(r',|;|&| feat\.? | ft\.? | x ', caseSensitive: false))
        .first;
    return fold(first)
        .replaceAll(RegExp(r'^the '), '')
        .replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  /// Versões que são outra gravação (ao vivo, acústica, remix…). Remaster,
  /// participações e afins não contam. O álbum também diz ("MTV Unplugged").
  static Set<String> version(String title, [String album = '']) {
    final t = fold(title);
    final tags = [
      ...RegExp(r'\(.*?\)|\[.*?\]').allMatches(t).map((m) => m.group(0)!),
      if (RegExp(r'\s-\s').hasMatch(t))
        t.substring(t.indexOf(RegExp(r'\s-\s'))),
    ].join(' ');
    final a = fold(album);
    bool has(String s, String re) => RegExp('\\b($re)\\b').hasMatch(s);
    // No álbum só o que é claramente ao vivo ("Live Through This" é estúdio).
    final liveAlbum =
        has(a, r'unplugged|acustico|ao vivo|en vivo|live (at|in|from|on)') ||
            RegExp(r'\(live\)|^live$').hasMatch(a);
    return {
      if (has(tags, 'live|ao vivo|en vivo|unplugged') || liveAlbum) 'live',
      if (has(tags, 'acoustic|acustico|unplugged') ||
          has(a, 'unplugged|acustico'))
        'acoustic',
      if (has(tags, 'remix|mix|rework')) 'remix',
      if (has(tags, 'demo')) 'demo',
      if (has(tags, 'instrumental|karaoke')) 'instrumental',
    };
  }

  /// Chave de "mesma gravação": título, artista e versão.
  static String key(RemoteTrack r) =>
      '${title(r.title)}|${artist(r.artist)}|${(version(r.title, r.album).toList()..sort()).join(',')}';

  /// Título sem o que vem entre parênteses/depois de " - " (para buscar).
  static String bare(String t) => t
      .replaceAll(RegExp(r'\(.*?\)|\[.*?\]'), ' ')
      .split(RegExp(r'\s-\s'))
      .first
      .trim();

  static bool same(RemoteTrack r, Track t) =>
      title(r.title) == title(t.title) &&
      sameArtist(r.artist, t.artist) &&
      setEquals(version(r.title, r.album), version(t.title, t.album));

  static bool sameArtist(String a, String b) {
    final ra = artist(a), ta = artist(b);
    if (ra.isEmpty || ta.isEmpty) return true;
    return ra == ta || ta.contains(ra) || ra.contains(ta);
  }

  /// A faixa do Jellyfin que corresponde a [r], se houver.
  static Track? find(RemoteTrack r, Iterable<Track> library) {
    for (final t in library) {
      if (same(r, t)) return t;
    }
    return null;
  }
}

/// Playlist de um serviço externo lida pelo SoulSync (para importar).
class ExternalPlaylist {
  final String name;
  final String? image;

  /// Origem e id no formato do espelho do SoulSync (`/api/mirror-playlist`).
  final String source;
  final String sourceId;
  final String url;
  final List<RemoteTrack> tracks;
  const ExternalPlaylist({
    required this.name,
    required this.source,
    required this.sourceId,
    required this.url,
    required this.tracks,
    this.image,
  });
}

/// Faixa do espelho de uma playlist monitorada, com o veredito do SoulSync.
class MirrorTrack {
  final RemoteTrack track;

  /// Onde está no Jellyfin: `on_playlist`, `duplicate` ou null (fora).
  final String? placement;

  /// `in_library`, `wishlisted`, `missing`, `needs_match` ou `unchecked`.
  final String? status;
  const MirrorTrack(this.track, this.placement, this.status);

  bool get onPlaylist => placement == 'on_playlist';
  bool get inLibrary => status == 'in_library';
}

/// Playlist monitorada: espelho no SoulSync que um "Playlist Pipeline"
/// agendado mantém igual à origem (relê, baixa o que falta e sincroniza com
/// o Jellyfin, mesmo com o app fechado).
class MonitoredPlaylist {
  final int mirrorId;
  final String name;
  final String source;
  final String? serverPlaylistId;
  final int? automationId;
  final String? syncedAt;
  const MonitoredPlaylist(this.mirrorId, this.name, this.source,
      this.serverPlaylistId, this.automationId, this.syncedAt);
}

/// Cliente do SoulSync (download para o servidor, descoberta, links).
/// Configurado em Configurações; a chave fica no armazenamento seguro.
class SoulSync extends ChangeNotifier {
  SoulSync._();
  static final instance = SoulSync._();

  static const _urlPref = 'soulsync_url';
  static const _keySecret = 'soulsync_key';

  final _http = GuardedClient();
  String _base = '';
  String _key = '';
  bool _loaded = false;

  bool get configured => _base.isNotEmpty && _key.isNotEmpty;
  String get url => _base;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final sp = await SharedPreferences.getInstance();
    _base = sp.getString(_urlPref) ?? '';
    _key = await SessionStore.readSecret(_keySecret) ?? '';
    notifyListeners();
    unawaited(refreshMonitored());
  }

  /// "192.168.1.10" → "http://192.168.1.10:8008" (porta padrão do SoulSync).
  static String normalizeUrl(String input) {
    var u = input.trim();
    if (u.isEmpty) return '';
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'http://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    final p = Uri.tryParse(u);
    // https sem porta: quase sempre atrás de um proxy reverso (443).
    if (p != null && p.host.isNotEmpty && !p.hasPort && p.scheme == 'http') {
      u = p.replace(port: 8008).toString();
      while (u.endsWith('/')) {
        u = u.substring(0, u.length - 1);
      }
    }
    return u;
  }

  /// Testa e salva. Devolve null se ok, ou a mensagem de erro.
  Future<String?> configure(String url, String key) async {
    final base = normalizeUrl(url);
    final k = key.trim();
    if (base.isEmpty && k.isEmpty) {
      await _save('', '');
      return null;
    }
    if (base.isEmpty || k.isEmpty) return 'Informe o endereço e a chave.';
    try {
      final r = await _http.get(Uri.parse('$base/api/v1/system/status'),
          headers: {
            'Authorization': 'Bearer $k'
          }).timeout(const Duration(seconds: 8));
      if (r.statusCode == 401 || r.statusCode == 403) {
        return 'Chave recusada pelo SoulSync (HTTP ${r.statusCode}).';
      }
      if (r.statusCode != 200) {
        return 'SoulSync respondeu HTTP ${r.statusCode}.';
      }
    } catch (e) {
      return 'Não foi possível conectar em $base ($e).';
    }
    await _save(base, k);
    return null;
  }

  Future<void> _save(String base, String key) async {
    final sp = await SharedPreferences.getInstance();
    base.isEmpty
        ? await sp.remove(_urlPref)
        : await sp.setString(_urlPref, base);
    await SessionStore.writeSecret(_keySecret, key.isEmpty ? null : key);
    _base = base;
    _key = key;
    notifyListeners();
  }

  Map<String, String> get headers => {'Authorization': 'Bearer $_key'};

  Future<dynamic> _call(String method, String path,
      {Object? body, Duration timeout = const Duration(seconds: 20)}) async {
    if (!configured) throw SoulSyncException('SoulSync não configurado.');
    final uri = Uri.parse('$_base$path');
    final h = {
      ...headers,
      if (body != null) 'Content-Type': 'application/json'
    };
    final http.Response r;
    try {
      r = await (switch (method) {
        'GET' => _http.get(uri, headers: h),
        'DELETE' => _http.delete(uri, headers: h),
        _ => _http.post(uri, headers: h, body: jsonEncode(body ?? {})),
      })
          .timeout(timeout);
    } catch (e) {
      throw SoulSyncException('SoulSync inacessível: $e');
    }
    dynamic j;
    try {
      j = jsonDecode(utf8.decode(r.bodyBytes));
    } catch (_) {
      throw SoulSyncException(
          'Resposta inválida do SoulSync (HTTP ${r.statusCode}).');
    }
    if (r.statusCode >= 400) {
      final err = j is Map
          ? (j['error'] is Map ? j['error']['message'] : j['error'])
          : null;
      throw SoulSyncException('${err ?? 'Erro'} (HTTP ${r.statusCode})');
    }
    // /api/v1 usa o envelope {success, data, error}; as rotas web, não.
    if (j is Map && j.containsKey('data') && j.containsKey('success')) {
      return j['data'];
    }
    return j;
  }

  // ── Busca ─────────────────────────────────────────────────────────────

  Future<List<RemoteTrack>> searchTracks(String q, {int limit = 30}) async {
    final d = await _call('POST', '/api/v1/search/tracks',
        body: {'query': q, 'limit': limit.clamp(1, 50)});
    return [
      for (final t in ((d['tracks'] as List?) ?? const []))
        RemoteTrack.fromSearch((t as Map).cast<String, dynamic>())
    ];
  }

  Future<List<RemoteArtist>> searchArtists(String q, {int limit = 5}) async {
    final d = await _call('POST', '/api/v1/search/artists',
        body: {'query': q, 'limit': limit});
    return [
      for (final a in ((d['artists'] as List?) ?? const []))
        RemoteArtist('${a['id']}', '${a['name']}', a['image_url'] as String?,
            (a['followers'] as num?)?.toInt() ?? 0)
    ];
  }

  /// Faixas populares do artista no catálogo externo (sem duplicatas de
  /// título: a mesma música aparece em várias coletâneas).
  Future<List<RemoteTrack>> artistTracks(String artist) async {
    final l = await searchTracks(artist, limit: 50);
    final want = TrackMatcher.artist(artist);
    final seen = <String>{};
    final out = <RemoteTrack>[];
    for (final t in l..sort((a, b) => b.popularity.compareTo(a.popularity))) {
      final a = TrackMatcher.artist(t.artist);
      if (a != want && !a.contains(want)) continue;
      if (seen.add(TrackMatcher.key(t))) out.add(t);
    }
    return out;
  }

  // ── Download no servidor ──────────────────────────────────────────────

  /// Põe a faixa na wishlist do SoulSync e dispara o download dela. Esse é o
  /// caminho completo do SoulSync: baixa, etiqueta, arquiva na biblioteca e
  /// pede ao servidor de mídia (Jellyfin) para escanear. Devolve se o
  /// download começou agora (false: já há um lote rodando; o SoulSync pega a
  /// faixa na próxima rodada, ou [startWishlist] de novo).
  Future<bool> queueDownload(RemoteTrack t) async {
    await _call('POST', '/api/links/action', body: {
      'action': 'download',
      'item': {
        'kind': 'track',
        'source': 'deezer',
        'id': t.id,
        'title': t.title,
        'artist': t.artist,
        'album': t.album.isEmpty ? t.title : t.album,
        if (t.duration != null) 'duration_ms': t.duration!.inMilliseconds,
        if (t.image != null) 'image_url': t.image,
      },
    });
    AppLog.info('soulsync: wishlist ${t.query}');
    return startWishlist([t.id]);
  }

  /// Baixa agora essas faixas da wishlist. false se um lote já está rodando.
  Future<bool> startWishlist(List<String> ids) async {
    try {
      await _call('POST', '/api/v1/wishlist/process', body: {'track_ids': ids});
      return true;
    } on SoulSyncException catch (e) {
      if ('$e'.contains('409')) return false;
      rethrow;
    }
  }

  /// Wishlist atual: id → motivo da última falha (null se ainda não tentou).
  Future<Map<String, ({String? reason, int retries})>> wishlist() async {
    final out = <String, ({String? reason, int retries})>{};
    for (var page = 1; page <= 5; page++) {
      final d =
          await _call('GET', '/api/v1/wishlist?limit=200&page=$page') as Map;
      final l = (d['tracks'] as List?) ?? const [];
      for (final t in l) {
        out['${t['spotify_track_id']}'] = (
          reason: t['failure_reason'] as String?,
          retries: (t['retry_count'] as num?)?.toInt() ?? 0,
        );
      }
      if (l.length < 200) break;
    }
    return out;
  }

  /// Transferências em andamento (texto bruto, para procurar a faixa).
  Future<String> transfers() async {
    final d = await _call('GET', '/api/downloads/status');
    return jsonEncode(d).toLowerCase();
  }

  /// A faixa já está arquivada na biblioteca do SoulSync?
  Future<bool> inLibrary(RemoteTrack t) async {
    final d = await _call('GET',
            '/api/library/v2/songs?search=${Uri.encodeQueryComponent(TrackMatcher.bare(t.title))}&limit=50')
        as Map;
    for (final s in ((d['songs'] as List?) ?? const [])) {
      final r = RemoteTrack(
          id: '${s['id']}',
          title: '${s['title']}',
          artist: '${s['artist_name']}',
          album: '${s['album_title'] ?? ''}');
      if (TrackMatcher.title(r.title) == TrackMatcher.title(t.title) &&
          TrackMatcher.sameArtist(r.artist, t.artist) &&
          setEquals(TrackMatcher.version(r.title, r.album),
              TrackMatcher.version(t.title, t.album))) {
        return true;
      }
    }
    return false;
  }

  /// Pede ao SoulSync que mande o servidor de mídia escanear.
  Future<void> requestScan(String reason) =>
      _call('POST', '/api/scan/request', body: {'reason': reason});

  // ── Descoberta (mixes) ────────────────────────────────────────────────

  Future<List<SoulMix>> mixes() async {
    final d = await _call('GET', '/api/player/discover-playlists') as Map;
    final out = <SoulMix>[];
    for (final s in ((d['sections'] as List?) ?? const [])) {
      for (final p in ((s['playlists'] as List?) ?? const [])) {
        out.add(SoulMix(
          '${p['key']}',
          '${p['name']}',
          '${p['blurb'] ?? ''}',
          '${s['id']}',
          '${s['label']}',
          [
            for (final c in ((p['cover_tiles'] as List?) ?? const []))
              '$c'.startsWith('/') ? '$_base$c' : '$c'
          ],
          (p['track_count'] as num?)?.toInt() ?? 0,
        ));
      }
    }
    return out;
  }

  Future<List<RemoteTrack>> mixTracks(String key) async {
    final d = await _call('GET', '/api/player/discover-playlists/$key') as Map;
    final p = (d['playlist'] ?? d) as Map;
    return [
      for (final s in ((p['songs'] as List?) ?? const []))
        RemoteTrack.fromSong((s as Map).cast<String, dynamic>(), base: _base)
    ];
  }

  /// Top músicas do país (Deezer/Apple), com indicação do que já existe.
  Future<List<RemoteTrack>> charts({String region = 'br'}) async {
    final d = await _call(
        'GET', '/api/discover/charts?kind=songs&region=$region',
        timeout: const Duration(seconds: 40)) as Map;
    return [
      for (final r in ((d['rows'] as List?) ?? const []))
        RemoteTrack.fromSong((r as Map).cast<String, dynamic>(), base: _base)
    ];
  }

  // ── Links externos ────────────────────────────────────────────────────

  Future<Map<String, dynamic>> resolveLink(String url) async =>
      ((await _call('POST', '/api/v1/links/resolve',
              body: {'url': url}, timeout: const Duration(seconds: 40))) as Map)
          .cast<String, dynamic>();

  /// Baixa tudo o que o link aponta (faixa ou álbum) no servidor.
  Future<void> downloadLink(String url) => _call('POST', '/api/links/action',
      body: {'action': 'download', 'url': url});

  // ── Importar playlist ─────────────────────────────────────────────────

  /// Lê as faixas de uma playlist (ou álbum) do Spotify, Deezer, Tidal,
  /// YouTube ou Apple Music pelas mesmas rotas que o site do SoulSync usa.
  /// Playlist pública do Spotify não precisa de conta configurada.
  Future<ExternalPlaylist> readPlaylist(String url) async {
    final u = url.trim();
    const long = Duration(seconds: 90);
    Map<String, dynamic> d;
    String source;
    String id;
    if (RegExp(r'spotify\.(com|link)', caseSensitive: false).hasMatch(u)) {
      d = await _map('POST', '/api/spotify/parse-public', {'url': u}, long);
      source = 'spotify_public';
      id = '${d['url_hash'] ?? d['id']}';
    } else if (RegExp(r'deezer\.(com|page\.link)', caseSensitive: false)
        .hasMatch(u)) {
      id = RegExp(r'playlist/(\d+)').firstMatch(u)?.group(1) ??
          await _resolvedId(u, 'playlist');
      d = await _map('GET', '/api/deezer/playlist/$id', null, long);
      source = 'deezer';
    } else if (RegExp(r'tidal\.com', caseSensitive: false).hasMatch(u)) {
      id = RegExp(r'playlist/([0-9a-fA-F-]{8,})').firstMatch(u)?.group(1) ??
          await _resolvedId(u, 'playlist');
      d = await _map('GET', '/api/tidal/playlist/$id', null, long);
      source = 'tidal';
    } else if (RegExp(r'youtube\.com|youtu\.be', caseSensitive: false)
        .hasMatch(u)) {
      d = await _map('POST', '/api/youtube/parse', {'url': u}, long);
      source = 'youtube';
      id = '${d['url_hash'] ?? d['id']}';
    } else if (RegExp(r'music\.apple\.com|itunes\.apple\.com',
            caseSensitive: false)
        .hasMatch(u)) {
      d = await _map('POST', '/api/itunes-link/parse', {'url': u}, long);
      source = 'itunes_link';
      id = '${d['url_hash'] ?? d['id']}';
    } else {
      throw SoulSyncException(
          'Link não suportado. Use uma playlist do Spotify, Deezer, Tidal, '
          'YouTube ou Apple Music.');
    }
    final tracks = [
      for (final t in ((d['tracks'] as List?) ?? const []))
        if (t is Map) externalTrack(t.cast<String, dynamic>())
    ]..removeWhere((t) => t.title.isEmpty);
    if (tracks.isEmpty) {
      throw SoulSyncException('O SoulSync não conseguiu ler as faixas deste '
          'link (playlist privada ou vazia?).');
    }
    return ExternalPlaylist(
      name: '${d['name'] ?? d['title'] ?? 'Playlist importada'}',
      image: d['image_url'] as String?,
      source: source,
      sourceId: id,
      url: u,
      tracks: tracks,
    );
  }

  Future<Map<String, dynamic>> _map(
      String method, String path, Object? body, Duration timeout) async {
    final d = await _call(method, path, body: body, timeout: timeout);
    if (d is! Map) throw SoulSyncException('Resposta inesperada do SoulSync.');
    if (d['error'] != null) throw SoulSyncException('${d['error']}');
    return d.cast<String, dynamic>();
  }

  Future<String> _resolvedId(String url, String kind) async {
    final r = await resolveLink(url);
    if (r['kind'] != kind || r['id'] == null) {
      throw SoulSyncException('Este link não é de uma $kind.');
    }
    return '${r['id']}';
  }

  /// Faixa de playlist externa; cada serviço usa um formato um pouco
  /// diferente (artistas como texto ou objeto, álbum como texto ou objeto).
  static RemoteTrack externalTrack(Map<String, dynamic> j) {
    final arts = j['artists'];
    final artist = arts is List
        ? arts
            .map((a) => a is Map ? '${a['name'] ?? ''}' : '$a')
            .where((a) => a.isNotEmpty)
            .join(', ')
        : '${j['artist'] ?? j['artist_name'] ?? ''}';
    final alb = j['album'];
    final album =
        alb is Map ? '${alb['name'] ?? ''}' : '${alb ?? j['album_name'] ?? ''}';
    String? img = [j['album_cover_url'], j['image_url'], j['thumbnail']]
        .whereType<String>()
        .where((u) => u.isNotEmpty)
        .firstOrNull;
    if (img == null && alb is Map && alb['images'] is List) {
      final l = alb['images'] as List;
      if (l.isNotEmpty && l.first is Map) {
        img = (l.first as Map)['url'] as String?;
      }
    }
    final ms = (j['duration_ms'] as num?)?.toInt();
    return RemoteTrack(
      id: '${j['id'] ?? j['source_track_id'] ?? ''}',
      title: '${j['name'] ?? j['title'] ?? j['track_name'] ?? ''}'.trim(),
      artist: artist.trim(),
      album: album == 'null' ? '' : album,
      duration: ms == null || ms <= 0 ? null : Duration(milliseconds: ms),
      image: img,
    );
  }

  /// A mesma faixa no catálogo que o SoulSync baixa (Deezer). Faixas vindas
  /// do Spotify, YouTube etc. têm ids de lá; o pedido de download precisa
  /// do id do catálogo. null se não houver correspondência segura.
  Future<RemoteTrack?> catalogTrack(RemoteTrack t) async {
    final l = await searchTracks(
        '${t.artist.split(',').first} ${TrackMatcher.bare(t.title)}',
        limit: 10);
    for (final r in l) {
      if (TrackMatcher.title(r.title) == TrackMatcher.title(t.title) &&
          TrackMatcher.sameArtist(t.artist, r.artist) &&
          setEquals(TrackMatcher.version(r.title, r.album),
              TrackMatcher.version(t.title, t.album))) {
        return r;
      }
    }
    return null;
  }

  // ── Playlists monitoradas ─────────────────────────────────────────────

  static const monitorHours = 12;
  static const _autoPrefix = 'Spotifin: monitorar ';
  var _monitored = <MonitoredPlaylist>[];

  /// Espelhos com pipeline agendado (carregado por [refreshMonitored]).
  List<MonitoredPlaylist> get monitored => _monitored;

  /// A playlist monitorada que corresponde à playlist [jellyfinId].
  MonitoredPlaylist? monitoredFor(String jellyfinId) {
    for (final m in _monitored) {
      if (m.serverPlaylistId == jellyfinId) return m;
    }
    return null;
  }

  Future<void> refreshMonitored() async {
    if (!configured) return;
    try {
      final mirrors = await _call('GET', '/api/mirrored-playlists');
      final autos = await _call('GET', '/api/automations');
      final byMirror = <int, int>{};
      for (final a in (autos is List
          ? autos
          : (autos as Map)['automations'] as List? ?? const [])) {
        if (a is! Map || a['action_type'] != 'playlist_pipeline') continue;
        var cfg = a['action_config'];
        if (cfg is String) cfg = jsonDecode(cfg);
        final pid = (cfg is Map) ? cfg['playlist_id'] : null;
        final id = int.tryParse('$pid');
        if (id != null) byMirror[id] = (a['id'] as num).toInt();
      }
      _monitored = [
        for (final m in (mirrors is List ? mirrors : const []))
          if (m is Map && byMirror.containsKey((m['id'] as num?)?.toInt()))
            MonitoredPlaylist(
              (m['id'] as num).toInt(),
              '${m['display_name'] ?? m['name'] ?? ''}',
              '${m['source'] ?? ''}',
              m['server_playlist_id'] as String?,
              byMirror[(m['id'] as num).toInt()],
              m['server_linked_at'] as String?,
            )
      ];
      notifyListeners();
    } catch (e) {
      AppLog.info('soulsync: monitoradas indisponíveis: $e');
    }
  }

  /// Espelha a playlist no SoulSync e agenda o pipeline completo (relê a
  /// origem, identifica, sincroniza com o Jellyfin e baixa o que falta), já
  /// rodando uma vez agora. A playlist aparece no Jellyfin do usuário pelo
  /// login que o SoulSync usa.
  Future<void> monitor(ExternalPlaylist pl, String name) async {
    final r = await _map(
        'POST',
        '/api/mirror-playlist',
        {
          'source': pl.source,
          'source_playlist_id': pl.sourceId,
          'name': name,
          'description': pl.url,
          if (pl.image != null) 'image_url': pl.image,
          'tracks': [
            for (final t in pl.tracks)
              {
                'track_name': t.title,
                'artist_name': t.artist,
                'album_name': t.album,
                'duration_ms': t.duration?.inMilliseconds ?? 0,
                'source_track_id': t.id,
                if (t.image != null) 'image_url': t.image,
              }
          ],
        },
        const Duration(seconds: 60));
    final mirrorId = (r['playlist_id'] as num?)?.toInt();
    if (mirrorId == null) {
      throw SoulSyncException('O SoulSync não criou o espelho.');
    }
    final a = await _map(
        'POST',
        '/api/automations',
        {
          'name': '$_autoPrefix$name',
          'trigger_type': 'schedule',
          'trigger_config': {'interval': monitorHours, 'unit': 'hours'},
          'action_type': 'playlist_pipeline',
          // reconcile: a playlist do Jellyfin segue a origem sem ser recriada
          // (o id dela não muda).
          'action_config': {'playlist_id': mirrorId, 'sync_mode': 'reconcile'},
          'then_actions': [],
          'group_name': 'Spotifin',
        },
        const Duration(seconds: 30));
    final autoId = (a['id'] as num?)?.toInt();
    if (autoId != null) {
      await _call('POST', '/api/automations/$autoId/run', body: const {});
    }
    AppLog.info('soulsync: monitorando "$name" (espelho $mirrorId)');
    await refreshMonitored();
  }

  final _lastSync = <int, DateTime>{};

  /// Roda agora o pipeline da playlist (relê a origem, baixa o que falta e
  /// põe no Jellyfin o que já chegou). No máximo uma vez a cada 5 min, a não
  /// ser que [force].
  Future<bool> syncNow(MonitoredPlaylist m, {bool force = false}) async {
    final id = m.automationId;
    if (id == null) return false;
    final last = _lastSync[m.mirrorId];
    if (!force &&
        last != null &&
        DateTime.now().difference(last).inMinutes < 5) {
      return false;
    }
    _lastSync[m.mirrorId] = DateTime.now();
    await _call('POST', '/api/automations/$id/run', body: const {});
    AppLog.info('soulsync: sincronizando "${m.name}"');
    return true;
  }

  /// Faixas do espelho (a origem como o SoulSync a viu na última leitura).
  Future<List<MirrorTrack>> mirrorTracks(int mirrorId) async {
    final d = await _map('GET', '/api/mirrored-playlists/$mirrorId', null,
        const Duration(seconds: 30));
    final out = <MirrorTrack>[];
    for (final t in ((d['tracks'] as List?) ?? const [])) {
      if (t is! Map) continue;
      final j = t.cast<String, dynamic>();
      var r = externalTrack(j);
      // A capa vem dentro do que o SoulSync identificou.
      if (r.image == null && j['extra_data'] is String) {
        try {
          final x = jsonDecode(j['extra_data'] as String);
          final img = (x is Map && x['matched_data'] is Map)
              ? (x['matched_data'] as Map)['image_url'] as String?
              : null;
          if (img != null && img.isNotEmpty) {
            r = RemoteTrack(
                id: r.id,
                title: r.title,
                artist: r.artist,
                album: r.album,
                duration: r.duration,
                image: img);
          }
        } catch (_) {}
      }
      if (r.title.isNotEmpty) {
        out.add(MirrorTrack(
            r, j['server_placement'] as String?, j['status'] as String?));
      }
    }
    return out;
  }

  /// Para de monitorar: tira o agendamento e o espelho do SoulSync. A
  /// playlist no Jellyfin continua como está.
  Future<void> stopMonitoring(MonitoredPlaylist m) async {
    if (m.automationId != null) {
      await _call('DELETE', '/api/automations/${m.automationId}');
    }
    await _call('DELETE', '/api/mirrored-playlists/${m.mirrorId}');
    await refreshMonitored();
  }

  static bool looksLikeLink(String s) => RegExp(
          r'^https?://(open\.spotify\.com|spotify\.link|music\.apple\.com|'
          r'(www\.)?deezer\.com|deezer\.page\.link|(www\.|listen\.)?tidal\.com|'
          r'(music\.)?youtube\.com|youtu\.be|soundcloud\.com|[\w-]+\.bandcamp\.com|'
          r'(www\.)?qobuz\.com|song\.link|album\.link)',
          caseSensitive: false)
      .hasMatch(s.trim());
}
