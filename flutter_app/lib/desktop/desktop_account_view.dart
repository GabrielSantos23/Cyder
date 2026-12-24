import 'dart:async';

import 'package:flutter/material.dart';

import '../avatar.dart';
import '../i18n.dart';
import '../spotify_mode.dart';
import 'desktop_motion.dart';
import 'desktop_theme_tokens.dart';
import 'soloist.dart';

/// Spotify is the only sign-in of the app.
class DesktopAccountView extends StatefulWidget {
  const DesktopAccountView({super.key, required this.nav});

  final DesktopNavController nav;

  @override
  State<DesktopAccountView> createState() => _DesktopAccountViewState();
}

class _DesktopAccountViewState extends State<DesktopAccountView> {
  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          width: 360,
        ),
      );
  }

  /// Songs only play through Spotify when Soloist has its program and key.
  bool get _soloistMissing => switch (SoloistService.instance.state) {
        SoloistState.off || SoloistState.noProgram || SoloistState.noKey || SoloistState.expired => true,
        _ => false,
      };

  Future<void> _spotifySignIn() async {
    if (!await signInToSpotify()) {
      _snack(tr('Não foi possível entrar no Spotify. Tente de novo'));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([spotifyUser, spotifySigningIn, SoloistService.instance]),
        builder: (context, _) {
          final cs = Theme.of(context).colorScheme;
          final user = spotifyUser.value;
          final (title, detail) = spotifySigningIn.value
              ? (tr('Conclua o login no navegador'), tr('A página do Spotify abriu no seu navegador.'))
              : user != null && _soloistMissing
                  ? (
                      tr('Falta configurar o Soloist'),
                      tr('Você entrou como {u}. Sem o Soloist, o app continua usando as outras fontes de música.').replaceAll('{u}', user),
                    )
              : user != null
                  ? (tr('Conectado ao Spotify'), '${tr('Conectado como')} $user')
                  : (tr('Entre com o Spotify'), tr('Suas curtidas e playlists aparecem aqui.'));
          final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(13));
          const padding = EdgeInsets.symmetric(vertical: 14);
          return Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: DesktopCascadeItem(
                  index: 0,
                  child: Container(
                    padding: const EdgeInsets.all(28),
                    decoration: DesktopTokens.panelDecoration(
                      context,
                      color: DesktopTokens.cardSurface(context),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(child: PolyStarburstMark(size: 48, color: cs.onSurface)),
                        const SizedBox(height: 16),
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          detail,
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13.5, height: 1.4, color: cs.onSurfaceVariant),
                        ),
                        const SizedBox(height: 24),
                        if (spotifySigningIn.value)
                          OutlinedButton(
                            onPressed: _spotifySignIn,
                            style: OutlinedButton.styleFrom(padding: padding, shape: shape),
                            child: Text(tr('Abrir de novo')),
                          )
                        else if (user != null) ...[
                          if (_soloistMissing) ...[
                            FilledButton(
                              onPressed: () {
                                widget.nav.settingsTab = 1;
                                widget.nav.selectTab(DesktopNavTab.settings);
                              },
                              style: FilledButton.styleFrom(padding: padding, shape: shape),
                              child: Text(tr('Configurar o Soloist')),
                            ),
                            const SizedBox(height: 10),
                          ],
                          OutlinedButton(
                            onPressed: signOutOfSpotify,
                            style: OutlinedButton.styleFrom(padding: padding, shape: shape),
                            child: Text(tr('Sair')),
                          ),
                        ]
                        else
                          FilledButton(
                            onPressed: _spotifySignIn,
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF1ED760),
                              foregroundColor: Colors.black,
                              padding: padding,
                              shape: shape,
                            ),
                            child: Text(tr('Entrar com o Spotify')),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
}
