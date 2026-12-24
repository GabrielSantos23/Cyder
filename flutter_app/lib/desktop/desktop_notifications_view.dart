// «Notificações»: a new version of the app and what the followed artists released.
import 'dart:async';

import 'package:flutter/material.dart';

import '../art.dart' show artImage;
import '../flow_surface.dart' show FlowTextVeil;
import '../i18n.dart';
import '../new_releases.dart';
import '../poly_liquid_loader.dart' show PolyLiquidLoader;
import '../settings_page.dart' show tick;
import 'desktop_motion.dart' show DesktopCascadeItem;
import 'desktop_theme_tokens.dart' show DesktopNavController, DesktopTokens;
import 'updater.dart' show UpdatePhase, installUpdate, updateStatus;

/// «3 de jan.» / «Jan 3» without a locale package.
String shortDate(DateTime d) {
  const pt = ['jan', 'fev', 'mar', 'abr', 'mai', 'jun', 'jul', 'ago', 'set', 'out', 'nov', 'dez'];
  const en = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return appLang.value == 'pt' ? '${d.day} de ${pt[d.month - 1]}.' : '${en[d.month - 1]} ${d.day}';
}

class DesktopNotificationsView extends StatefulWidget {
  const DesktopNotificationsView({super.key, required this.nav});

  final DesktopNavController nav;

  @override
  State<DesktopNotificationsView> createState() => _DesktopNotificationsViewState();
}

class _DesktopNotificationsViewState extends State<DesktopNotificationsView> {
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    unreadNotifications.addListener(_markRead);
    _markRead();
  }

  @override
  void dispose() {
    unreadNotifications.removeListener(_markRead);
    super.dispose();
  }

  void _markRead() {
    if (unreadNotifications.value == 0) return;
    // After the frame: the bell listens too and may be building now.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(markNotificationsRead().catchError((_) {})),
    );
  }

  Future<void> _refresh() async {
    if (_checking) return;
    tick();
    setState(() => _checking = true);
    try {
      await checkNewReleases();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Não deu certo — verifique a internet'))),
        );
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    return LayoutBuilder(
      builder: (context, constraints) {
        final hPad = (constraints.maxWidth * 0.032).clamp(20.0, 48.0);
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(hPad, 16, hPad, DesktopTokens.pageEndPadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DesktopCascadeItem(
                index: 0,
                child: Row(
                  children: [
                    Expanded(
                      child: FlowTextVeil(
                        padX: 24,
                        padY: 12,
                        child: Text(
                          tr('Notificações'),
                          style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.6,
                                color: ink,
                              ),
                        ),
                      ),
                    ),
                    if (_checking)
                      const SizedBox.square(
                        dimension: 34,
                        child: Padding(
                          padding: EdgeInsets.all(7),
                          child: PolyLiquidLoader(strokeWidth: 2),
                        ),
                      )
                    else
                      IconButton(
                        tooltip: tr('Atualizar'),
                        onPressed: _refresh,
                        iconSize: 17,
                        icon: Icon(Icons.refresh_rounded, color: ink.withValues(alpha: 0.84)),
                        style: IconButton.styleFrom(
                          fixedSize: const Size.square(34),
                          minimumSize: const Size.square(34),
                          padding: EdgeInsets.zero,
                          backgroundColor: ink.withValues(alpha: isDark ? 0.055 : 0.045),
                          side: BorderSide(color: ink.withValues(alpha: 0.12)),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              DesktopCascadeItem(
                index: 1,
                child: ListenableBuilder(
                  listenable: Listenable.merge([newReleases, updateStatus]),
                  builder: (context, _) => _events(ink, isDark),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _events(Color ink, bool isDark) {
    final update = updateStatus.value;
    final rows = [
      if (update != null)
        _row(
          ink: ink,
          picture: Icon(Icons.system_update_alt_rounded, size: 20, color: ink),
          title: tr('Waveform {v} disponível').replaceAll('{v}', update.version),
          detail: update.phase == UpdatePhase.downloading
              ? tr('Baixando… {p}%').replaceAll('{p}', '${update.percent}')
              : tr('O app reinicia para instalar.'),
          onTap: update.phase == UpdatePhase.downloading ? null : installUpdate,
        ),
      for (final r in newReleases.value)
        _row(
          ink: ink,
          picture: r.album.artwork == null
              ? Icon(Icons.album_rounded, size: 20, color: ink)
              : artImage(r.album.artwork!, size: 44),
          title: r.album.title,
          detail: [
            r.album.artist,
            switch (r.album.kind) {
              'single' => tr('Novo single'),
              'ep' => tr('Novo EP'),
              _ => tr('Novo álbum'),
            },
            shortDate(r.foundAt),
          ].join(' · '),
          onTap: () => widget.nav.openCatalogAlbumView(r.album),
        ),
    ];
    final hairline = Divider(
      height: 1,
      thickness: 1,
      color: ink.withValues(alpha: isDark ? 0.085 : 0.105),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            tr('Lançamentos').toUpperCase(),
            style: TextStyle(
              fontSize: 10.2,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.3,
              color: ink.withValues(alpha: isDark ? 0.56 : 0.60),
            ),
          ),
        ),
        hairline,
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Row(
              children: [
                Icon(
                  Icons.notifications_none_rounded,
                  size: 19,
                  color: ink.withValues(alpha: 0.5),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    tr('Quando um artista que você segue lançar algo, aparece aqui.'),
                    style: TextStyle(
                      fontSize: 13,
                      color: ink.withValues(alpha: isDark ? 0.56 : 0.60),
                    ),
                  ),
                ),
              ],
            ),
          ),
        for (final (i, row) in rows.indexed) ...[if (i > 0) hairline, row],
      ],
    );
  }

  Widget _row({
    required Color ink,
    required Widget picture,
    required String title,
    required String detail,
    required VoidCallback? onTap,
  }) =>
      Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          hoverColor: ink.withValues(alpha: 0.035),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 11),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: ColoredBox(
                    color: ink.withValues(alpha: 0.07),
                    child: SizedBox.square(dimension: 44, child: Center(child: picture)),
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: ink),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.4, color: ink.withValues(alpha: 0.60)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}
