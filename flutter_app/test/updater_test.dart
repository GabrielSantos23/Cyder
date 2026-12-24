import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/desktop/updater.dart';

void main() {
  test('compares versions by number', () {
    expect(isNewerVersion('v0.15.10', '0.15.9'), isTrue);
    expect(isNewerVersion('v1.0.0', '0.99.99'), isTrue);
    expect(isNewerVersion('v0.15.0', '0.15.0'), isFalse);
    expect(isNewerVersion('v0.14.6', '0.15.0'), isFalse);
  });

  test('swaps the launcher and keeps the old one aside', () async {
    final dir = await Directory.systemTemp.createTemp('cyder-updater');
    addTearDown(() => dir.delete(recursive: true));
    final exe = File('${dir.path}/cyder.exe')..writeAsStringSync('old');
    await swapLauncher(exe, 'new'.codeUnits);
    expect(exe.readAsStringSync(), 'new');
    expect(File('${exe.path}.poly-old').readAsStringSync(), 'old');
  });
}
