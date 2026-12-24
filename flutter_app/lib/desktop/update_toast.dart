import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../i18n.dart';
import 'updater.dart';

/// Corner toast for a new version. It stays until the person installs or closes it.
class UpdateToast extends StatelessWidget {
  const UpdateToast({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<UpdateStatus?>(
    valueListenable: updateStatus,
    builder: (context, update, _) => AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 180),
      child: update == null ? const SizedBox.shrink() : _card(context, update),
    ),
  );

  Widget _card(BuildContext context, UpdateStatus update) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = dark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final paper = dark ? const Color(0xFF131317) : const Color(0xFFFBFAF6);
    final busy = update.phase == UpdatePhase.downloading;
    final (title, detail, action, onAction) = switch (update.phase) {
      UpdatePhase.available => (
        tr('Waveform {v} disponível').replaceAll('{v}', update.version),
        tr('O app reinicia para instalar.'),
        tr('Instalar'),
        installUpdate,
      ),
      UpdatePhase.downloading => (
        tr('Baixando… {p}%').replaceAll('{p}', '${update.percent}'),
        tr('O app reinicia ao terminar.'),
        null,
        null,
      ),
      UpdatePhase.failed => (
        tr('A atualização falhou'),
        tr('Verifique a internet e tente de novo.'),
        tr('Tentar novamente'),
        installUpdate,
      ),
      UpdatePhase.manual => (
        tr('Instale pelo site'),
        tr('O Windows não deixou trocar o app nesta pasta.'),
        tr('Abrir o site'),
        () => launchUrl(Uri.parse(updatePage), mode: LaunchMode.externalApplication),
      ),
    };
    return Container(
      // One key for every phase: only showing and hiding fades.
      key: const ValueKey('update-toast'),
      width: 320,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: paper,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ink.withValues(alpha: 0.14)),
        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: !busy,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: ink),
                ),
                const SizedBox(height: 4),
                Text(detail, style: TextStyle(fontSize: 13, height: 1.35, color: ink.withValues(alpha: 0.72))),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (busy)
            LinearProgressIndicator(
              value: update.percent / 100,
              color: ink,
              backgroundColor: ink.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(2),
            )
          else
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: dismissUpdate,
                    style: _style(ink, Colors.transparent),
                    child: Text(tr('Agora não')),
                  ),
                  FilledButton(onPressed: onAction, style: _style(paper, ink), child: Text(action!)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static ButtonStyle _style(Color text, Color fill) => ButtonStyle(
    foregroundColor: WidgetStatePropertyAll(text),
    backgroundColor: WidgetStatePropertyAll(fill),
    overlayColor: WidgetStatePropertyAll(text.withValues(alpha: 0.12)),
    side: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.focused) ? const BorderSide(color: Color(0xFF6E8BFF), width: 2) : null,
    ),
    minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.standard,
    shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
    textStyle: const WidgetStatePropertyAll(TextStyle(fontFamily: 'Onest', fontSize: 13, fontWeight: FontWeight.w600)),
  );
}
