import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/confirm_dialog.dart';
import 'package:waveform/i18n.dart';
import 'package:waveform/theme.dart';

void main() {
  tearDown(() {
    appLang.value = 'pt';
  });

  testWidgets('showPolyConfirmDialog renders title, message, Sim/Não and returns false on Não', (tester) async {
    bool? result;

    await tester.pumpWidget(
      MaterialApp(
        theme: polyTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showPolyConfirmDialog(
                  context,
                  title: 'Excluir a playlist?',
                  message: 'A playlist será excluída permanentemente.',
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Excluir a playlist?'), findsOneWidget);
    expect(find.text('A playlist será excluída permanentemente.'), findsOneWidget);
    expect(find.text('Não'), findsOneWidget);
    expect(find.text('Sim'), findsOneWidget);

    await tester.tap(find.text('Não'));
    await tester.pumpAndSettle();

    expect(result, isFalse);
    expect(find.text('Excluir a playlist?'), findsNothing);
  });

  testWidgets('showPolyConfirmDialog returns true on Sim', (tester) async {
    bool? result;

    await tester.pumpWidget(
      MaterialApp(
        theme: polyTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showPolyConfirmDialog(
                  context,
                  title: 'Sair da conta?',
                  message: 'Os dados ficarão no dispositivo, mas a sincronização vai parar.',
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Sair da conta?'), findsOneWidget);
    expect(find.text('Os dados ficarão no dispositivo, mas a sincronização vai parar.'), findsOneWidget);
    expect(find.text('Não'), findsOneWidget);
    expect(find.text('Sim'), findsOneWidget);

    await tester.tap(find.text('Sim'));
    await tester.pumpAndSettle();

    expect(result, isTrue);
    expect(find.text('Sair da conta?'), findsNothing);
  });

  testWidgets('showPolyConfirmDialog supports non-danger accent, English labels, and 280dp Fold cover width', (tester) async {
    tester.view.physicalSize = const Size(280 * 2, 650 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    appLang.value = 'en';

    bool? result;

    await tester.pumpWidget(
      MaterialApp(
        theme: polyTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showPolyConfirmDialog(
                  context,
                  title: tr('Redefinir o equalizador?'),
                  message: tr('Todas as bandas do equalizador voltarão a 0 dB.'),
                  isDanger: false,
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Reset equalizer?'), findsOneWidget);
    expect(find.text('All equalizer bands will return to 0 dB.'), findsOneWidget);
    expect(find.text('No'), findsOneWidget);
    expect(find.text('Yes'), findsOneWidget);

    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();

    expect(result, isTrue);
  });
}
