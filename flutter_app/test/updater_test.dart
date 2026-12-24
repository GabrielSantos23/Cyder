import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/desktop/update_toast.dart';
import 'package:waveform/desktop/updater.dart';

void main() {
  testWidgets('the toast offers the update, shows progress and closes', (tester) async {
    addTearDown(() => updateStatus.value = null);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: UpdateToast())));
    expect(find.text('Instalar'), findsNothing);
    const update = UpdateStatus('0.16.0', '', '');
    updateStatus.value = update;
    await tester.pumpAndSettle();
    expect(find.text('Waveform 0.16.0 disponível'), findsOneWidget);
    expect(find.text('Instalar'), findsOneWidget);
    updateStatus.value = update.at(UpdatePhase.downloading, 40);
    await tester.pumpAndSettle();
    expect(find.text('Baixando… 40%'), findsOneWidget);
    expect(find.text('Agora não'), findsNothing);
    updateStatus.value = update.at(UpdatePhase.failed);
    await tester.pumpAndSettle();
    expect(find.text('Tentar novamente'), findsOneWidget);
    await tester.tap(find.text('Agora não'));
    await tester.pumpAndSettle();
    expect(updateStatus.value, isNull);
    expect(find.text('Tentar novamente'), findsNothing);
  });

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
