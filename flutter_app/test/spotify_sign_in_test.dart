import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/api.dart';
import 'package:waveform/desktop/desktop_account_view.dart';
import 'package:waveform/desktop/desktop_theme_tokens.dart';
import 'package:waveform/spotify_mode.dart';

void main() {
  testWidgets('Spotify is the only sign-in on the account screen', (tester) async {
    Api.instance.account.value = null;
    addTearDown(() {
      spotifyUser.value = null;
      spotifySigningIn.value = false;
    });
    final nav = DesktopNavController();
    addTearDown(nav.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DesktopAccountView(nav: nav))));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Entrar com o Spotify'), findsOneWidget);
    expect(find.bySubtype<ButtonStyleButton>(), findsOneWidget);
    spotifySigningIn.value = true;
    await tester.pump();
    expect(find.text('Abrir de novo'), findsOneWidget);
    spotifySigningIn.value = false;
    spotifyUser.value = 'ana';
    await tester.pump();
    expect(find.text('Conectado como ana'), findsOneWidget);
    expect(find.text('Sair'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
