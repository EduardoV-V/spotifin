import 'package:flutter_test/flutter_test.dart';
import 'package:spotifin/core/jellyfin/jellyfin_client.dart';

void main() {
  test('descarta gêneros com lixo binário da tag', () {
    expect(JellyfinClient.readableGenre('acid rock'), isTrue);
    expect(JellyfinClient.readableGenre('MPB'), isTrue);
    expect(JellyfinClient.readableGenre('J-Pop · アニメ'), isTrue);
    expect(JellyfinClient.readableGenre('\x10\x10\x18\x1a ."&\nB'), isFalse);
    expect(JellyfinClient.readableGenre('Rock\uFFFD'), isFalse);
    expect(JellyfinClient.readableGenre('  '), isFalse);
  });
}
