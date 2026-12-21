import 'package:flutter_test/flutter_test.dart';
import 'package:spotifin/core/soulsync/soulsync.dart';

void main() {
  test('lê faixas no formato de cada serviço', () {
    // Spotify público: artistas e álbum como objetos.
    final sp = SoulSync.externalTrack({
      'id': '3zOY',
      'name': 'Stop The Wedding!',
      'artists': [
        {'name': 'Ashe'},
        {'name': 'Outro'}
      ],
      'album': {
        'name': 'Disco',
        'images': [
          {'url': 'https://img/1.jpg'}
        ]
      },
      'duration_ms': 198840,
    });
    expect(sp.title, 'Stop The Wedding!');
    expect(sp.artist, 'Ashe, Outro');
    expect(sp.album, 'Disco');
    expect(sp.image, 'https://img/1.jpg');
    expect(sp.duration, const Duration(milliseconds: 198840));

    // Deezer: artistas e álbum como texto.
    final dz = SoulSync.externalTrack({
      'id': '4439896411',
      'name': 'Resenha 011',
      'artists': ['DG e Batidão Stronda'],
      'album': 'Resenha 011',
      'album_cover_url': 'https://img/2.jpg',
      'duration_ms': 489000,
    });
    expect(dz.artist, 'DG e Batidão Stronda');
    expect(dz.album, 'Resenha 011');
    expect(dz.image, 'https://img/2.jpg');

    // YouTube: título e artista soltos, sem álbum nem duração.
    final yt = SoulSync.externalTrack({'title': 'Black', 'artist': 'Pearl Jam'});
    expect(yt.title, 'Black');
    expect(yt.artist, 'Pearl Jam');
    expect(yt.album, '');
    expect(yt.duration, isNull);
  });
}
