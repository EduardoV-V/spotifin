import 'package:flutter/material.dart';

import '../../app/app_scope.dart';
import '../../app/theme.dart';
import '../../core/jellyfin/models.dart';
import '../../core/soulsync/server_downloads.dart';
import '../../core/soulsync/soulsync.dart';
import '../../widgets/smooth_scroll.dart';
import '../../widgets/track_tile.dart';
import 'remote_track_tile.dart';

/// Capa em mosaico 2x2 de um mix do SoulSync.
class MixCover extends StatelessWidget {
  final SoulMix mix;
  final double size;
  const MixCover(this.mix, {super.key, required this.size});

  @override
  Widget build(BuildContext context) {
    final c = mix.covers;
    if (c.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            gradient: const LinearGradient(
                colors: [Color(0xFF1DB954), Color(0xFF0D5C2A)])),
        child: const Icon(Icons.auto_awesome, size: 48),
      );
    }
    if (c.length < 4) return RemoteCover(c.first, size: size, radius: 6);
    final h = size / 2;
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: size,
        height: size,
        child: Column(children: [
          Row(children: [
            RemoteCover(c[0], size: h, radius: 0),
            RemoteCover(c[1], size: h, radius: 0),
          ]),
          Row(children: [
            RemoteCover(c[2], size: h, radius: 0),
            RemoteCover(c[3], size: h, radius: 0),
          ]),
        ]),
      ),
    );
  }
}

/// Um mix do SoulSync: o que está no Jellyfin toca; o que falta pode ser
/// baixado no servidor.
class MixPage extends StatefulWidget {
  final SoulMix mix;
  const MixPage({super.key, required this.mix});
  @override
  State<MixPage> createState() => _MixPageState();
}

class _MixPageState extends State<MixPage> {
  /// Na ordem do mix: faixa do Jellyfin (tocável) ou a remota.
  List<(RemoteTrack, Track?)>? _rows;
  String? _error;
  bool _init = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_init) return;
    _init = true;
    _load();
  }

  Future<void> _load() async {
    final client = AppScope.of(context).client;
    try {
      final remote = await SoulSync.instance.mixTracks(widget.mix.key);
      // Uma busca por artista cobre a maior parte do mix.
      final byArtist = <String, List<Track>>{};
      final artists = {for (final r in remote) r.artist.split(',').first.trim()};
      await Future.wait(artists.map((a) async {
        try {
          byArtist[a] = await client.artistTracks(a);
        } catch (_) {
          byArtist[a] = const [];
        }
      }));
      final rows = <(RemoteTrack, Track?)>[];
      for (final r in remote) {
        var hit = TrackMatcher.find(
            r, byArtist[r.artist.split(',').first.trim()] ?? const []);
        if (hit == null) {
          try {
            hit = TrackMatcher.find(r, await client.searchTracks(r.title, limit: 20));
          } catch (_) {}
        }
        rows.add((r, hit));
      }
      if (mounted) setState(() => _rows = rows);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  List<Track> get _playable =>
      [for (final r in _rows ?? const <(RemoteTrack, Track?)>[]) if (r.$2 != null) r.$2!];

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final player = AppScope.of(context).player;
    final missing = [for (final r in rows ?? const <(RemoteTrack, Track?)>[]) if (r.$2 == null) r.$1];
    return Scaffold(
      appBar: AppBar(title: Text(widget.mix.name)),
      body: rows == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(_error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: AppColors.textSecondary))))
          : SmoothListView(
              padding: EdgeInsets.only(bottom: bottomReserve(context)),
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    MixCover(widget.mix, size: 140),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(widget.mix.sectionLabel,
                            style: const TextStyle(color: AppColors.textSecondary)),
                        Text(widget.mix.name,
                            style: const TextStyle(
                                fontSize: 24, fontWeight: FontWeight.w800)),
                        if (widget.mix.blurb.isNotEmpty)
                          Text(widget.mix.blurb,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: AppColors.textSecondary)),
                        const SizedBox(height: 4),
                        Text(
                            '${_playable.length} no servidor'
                            '${missing.isEmpty ? '' : ' • ${missing.length} fora'}',
                            style: const TextStyle(color: AppColors.textSecondary)),
                      ]),
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(children: [
                    if (missing.isNotEmpty)
                      TextButton.icon(
                        icon: const Icon(Icons.cloud_download_outlined, size: 18),
                        label: Text('Baixar faltantes (${missing.length})'),
                        onPressed: () {
                          final sd = ServerDownloads.instance;
                          for (final t in missing) {
                            if (sd.forTrack(t) == null) sd.request(t);
                          }
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: Text('${missing.length} músicas pedidas ao SoulSync')));
                        },
                      ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.shuffle),
                      onPressed: _playable.isEmpty
                          ? null
                          : () => player.playQueue(List.of(_playable)..shuffle(), 0,
                              source: widget.mix.name),
                    ),
                    IconButton.filled(
                      style: IconButton.styleFrom(
                          backgroundColor: AppColors.accent,
                          foregroundColor: Colors.black),
                      iconSize: 32,
                      icon: const Icon(Icons.play_arrow),
                      onPressed: _playable.isEmpty
                          ? null
                          : () => player.playQueue(_playable, 0, source: widget.mix.name),
                    ),
                  ]),
                ),
                for (final r in rows)
                  r.$2 != null
                      ? TrackTile(
                          track: r.$2!,
                          onTap: () => player.playQueue(_playable,
                              _playable.indexOf(r.$2!), source: widget.mix.name))
                      : RemoteTrackTile(r.$1),
              ],
            ),
    );
  }
}
