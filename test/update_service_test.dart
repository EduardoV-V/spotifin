import 'package:flutter_test/flutter_test.dart';
import 'package:spotifin/core/update/update_service.dart';

void main() {
  test('compara versões', () {
    expect(UpdateService.isNewer('v1.1.0', '1.0.2'), isTrue);
    expect(UpdateService.isNewer('v1.0.10', '1.0.9'), isTrue);
    expect(UpdateService.isNewer('v1.0.2', '1.1.0'), isFalse);
    expect(UpdateService.isNewer('v1.1.0', '1.1.0'), isFalse);
    expect(UpdateService.isNewer('lixo', '1.0.0'), isFalse);
  });

  test('escolhe o arquivo do release por sistema', () {
    const names = [
      'build-manifest.json',
      'Spotifin_AndroidARM64_v1.1.0.apk',
      'Spotifin_Android_v1.1.0.apk',
      'Spotifin_Android_v1.1.0.apk.sha256',
      'Spotifin_Windows_x64_v1.1.0.zip',
      'Spotifin_Windows_x64_v1.1.0_Setup.exe',
      'Spotifin_Windows_x64_v1.1.0_Setup.exe.sha256',
      'Spotifin_LinuxX64_v1.1.0.deb',
    ];
    expect(UpdateService.pickAsset(names, 'windows'),
        'Spotifin_Windows_x64_v1.1.0_Setup.exe');
    expect(UpdateService.pickAsset(names, 'android'),
        'Spotifin_Android_v1.1.0.apk');
    expect(UpdateService.pickAsset(names, 'linux'), isNull);
  });
}
