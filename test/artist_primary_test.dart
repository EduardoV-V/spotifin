import 'package:flutter_test/flutter_test.dart';
import 'package:spotifin/core/artists/artist_info_service.dart';

void main() {
  group('ArtistInfoService.primary', () {
    test('primeiro de uma lista separada por vírgula', () {
      expect(ArtistInfoService.primary('Shakira, Bizarrap'), 'Shakira');
    });
    test('feat / ft / ;  (mas não separa nomes com &)', () {
      expect(ArtistInfoService.primary('Shakira feat. Maluma'), 'Shakira');
      expect(ArtistInfoService.primary('Shakira ft Maluma'), 'Shakira');
      expect(ArtistInfoService.primary('Simon & Garfunkel'), 'Simon & Garfunkel');
      expect(ArtistInfoService.primary('A; B'), 'A');
    });
    test('não corta "Tyler, The Creator"', () {
      expect(ArtistInfoService.primary('Tyler, The Creator'),
          'Tyler, The Creator');
      expect(ArtistInfoService.primary('Tyler, The Creator, Kali Uchis'),
          'Tyler, The Creator');
    });
    test('nome simples', () {
      expect(ArtistInfoService.primary('  Coldplay '), 'Coldplay');
    });
  });
}
