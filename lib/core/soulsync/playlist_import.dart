import '../jellyfin/jellyfin_client.dart';
import '../jellyfin/models.dart';
import 'soulsync.dart';

/// Uma faixa da playlist externa e a correspondente no servidor (se houver).
class ImportRow {
  final RemoteTrack remote;
  final Track? local;
  const ImportRow(this.remote, this.local);
  bool get onServer => local != null;
}

/// Compara as faixas de uma playlist externa com a biblioteca do Jellyfin,
/// mantendo a ordem da origem. Usa o mesmo critério do resto do app
/// ([TrackMatcher]: título, artista e versão ao vivo/acústica/remix).
Future<List<ImportRow>> matchWithLibrary(
    JellyfinClient client, List<RemoteTrack> tracks) async {
  final lib = await client.allTracks();
  final byTitle = <String, List<Track>>{};
  for (final t in lib) {
    (byTitle[TrackMatcher.title(t.title)] ??= []).add(t);
  }
  return [
    for (final r in tracks)
      ImportRow(r, TrackMatcher.find(r, byTitle[TrackMatcher.title(r.title)] ?? const []))
  ];
}
