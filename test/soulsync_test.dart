import 'package:flutter_test/flutter_test.dart';
import 'package:spotifin/core/jellyfin/models.dart';
import 'package:spotifin/core/soulsync/soulsync.dart';

Track _t(String title, String artist, [String album = 'x']) => Track.fromJson({
      'Id': title,
      'Name': title,
      'AlbumArtist': artist,
      'Artists': [artist],
      'Album': album,
    });

void main() {
  test('normalizeUrl usa a porta padrão do SoulSync', () {
    expect(SoulSync.normalizeUrl('192.168.1.198'), 'http://192.168.1.198:8008');
    expect(SoulSync.normalizeUrl('192.168.1.198:5030/'), 'http://192.168.1.198:5030');
    expect(SoulSync.normalizeUrl('https://ss.exemplo.com'), 'https://ss.exemplo.com');
    expect(SoulSync.normalizeUrl(''), '');
  });

  test('matcher ignora remaster, participações e acentos', () {
    const r = RemoteTrack(
        id: '1', title: "Hips Don't Lie (feat. Wyclef Jean)", artist: 'Shakira');
    expect(TrackMatcher.same(r, _t("Hips Don't Lie", 'Shakira')), isTrue);
    const b = RemoteTrack(id: '2', title: 'Blackbird', artist: 'The Beatles');
    expect(TrackMatcher.same(b, _t('Blackbird - Remastered 2009', 'The Beatles')), isTrue);
    const c = RemoteTrack(id: '3', title: 'Ainda É Cedo', artist: 'Legião Urbana');
    expect(TrackMatcher.same(c, _t('Ainda e Cedo', 'Legiao Urbana')), isTrue);
    expect(TrackMatcher.same(b, _t('Yesterday', 'The Beatles')), isFalse);
    expect(TrackMatcher.same(b, _t('Blackbird', 'Alter Bridge')), isFalse);
  });

  test('versões ao vivo/acústicas não se confundem com a de estúdio', () {
    const u = RemoteTrack(
        id: '1', title: 'Black (Live MTV Unplugged)', artist: 'Pearl Jam',
        album: 'MTV Unplugged');
    expect(TrackMatcher.same(u, _t('Black', 'Pearl Jam', 'Ten')), isFalse);
    expect(TrackMatcher.same(u, _t('Black (Live MTV Unplugged)', 'Pearl Jam', 'MTV Unplugged')), isTrue);
    expect(TrackMatcher.same(u, _t('Black', 'Pearl Jam', 'MTV Unplugged')), isTrue);
    const s = RemoteTrack(id: '2', title: 'Black', artist: 'Pearl Jam', album: 'Ten');
    expect(TrackMatcher.same(s, _t('Black - 2004 Remaster', 'Pearl Jam', 'Ten')), isTrue);
    expect(TrackMatcher.same(s, _t("Black (Brendan O'Brien Mix)", 'Pearl Jam', 'Ten Redux')), isFalse);
    const h = RemoteTrack(id: '3', title: 'Violet', artist: 'Hole', album: 'Live Through This');
    expect(TrackMatcher.same(h, _t('Violet', 'Hole', 'Live Through This')), isTrue);
  });

  test('detecta links de serviços externos', () {
    expect(SoulSync.looksLikeLink('https://open.spotify.com/playlist/abc'), isTrue);
    expect(SoulSync.looksLikeLink('https://www.deezer.com/br/album/1'), isTrue);
    expect(SoulSync.looksLikeLink('shakira'), isFalse);
  });
}
