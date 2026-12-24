import 'package:flutter/material.dart';

import 'i18n.dart';
import 'theme.dart' show polyFontFallback;

class CountryFlagOption {
  const CountryFlagOption({
    required this.flag,
    required this.ru,
    required this.en,
    required this.code,
  });

  final String flag;
  final String ru;
  final String en;
  final String code;

  String get label => appLang.value == 'en' ? en : ru;
}

const List<CountryFlagOption> kCountryFlags = [
  CountryFlagOption(flag: '🇷🇺', ru: 'Rússia', en: 'Russia', code: 'RU'),
  CountryFlagOption(flag: '🇯🇵', ru: 'Japão', en: 'Japan', code: 'JP'),
  CountryFlagOption(flag: '🇨🇳', ru: 'China', en: 'China', code: 'CN'),
  CountryFlagOption(flag: '🇰🇿', ru: 'Cazaquistão', en: 'Kazakhstan', code: 'KZ'),
  CountryFlagOption(flag: '🇧🇾', ru: 'Belarus', en: 'Belarus', code: 'BY'),
  CountryFlagOption(flag: '🇺🇦', ru: 'Ucrânia', en: 'Ukraine', code: 'UA'),
  CountryFlagOption(flag: '🇺🇸', ru: 'EUA', en: 'USA', code: 'US'),
  CountryFlagOption(flag: '🇰🇷', ru: 'Coreia do Sul', en: 'South Korea', code: 'KR'),
  CountryFlagOption(flag: '🇩🇪', ru: 'Alemanha', en: 'Germany', code: 'DE'),
  CountryFlagOption(flag: '🇬🇧', ru: 'Reino Unido', en: 'UK', code: 'GB'),
  CountryFlagOption(flag: '🇫🇷', ru: 'França', en: 'France', code: 'FR'),
  CountryFlagOption(flag: '🇮🇹', ru: 'Itália', en: 'Italy', code: 'IT'),
  CountryFlagOption(flag: '🇪🇸', ru: 'Espanha', en: 'Spain', code: 'ES'),
  CountryFlagOption(flag: '🇹🇷', ru: 'Turquia', en: 'Turkey', code: 'TR'),
  CountryFlagOption(flag: '🇵🇱', ru: 'Polônia', en: 'Poland', code: 'PL'),
  CountryFlagOption(flag: '🇦🇲', ru: 'Armênia', en: 'Armenia', code: 'AM'),
  CountryFlagOption(flag: '🇬🇪', ru: 'Geórgia', en: 'Georgia', code: 'GE'),
  CountryFlagOption(flag: '🇦🇿', ru: 'Azerbaijão', en: 'Azerbaijan', code: 'AZ'),
  CountryFlagOption(flag: '🇺🇿', ru: 'Uzbequistão', en: 'Uzbekistan', code: 'UZ'),
  CountryFlagOption(flag: '🇰🇬', ru: 'Quirguistão', en: 'Kyrgyzstan', code: 'KG'),
  CountryFlagOption(flag: '🇲🇩', ru: 'Moldávia', en: 'Moldova', code: 'MD'),
  CountryFlagOption(flag: '🇱🇻', ru: 'Letônia', en: 'Latvia', code: 'LV'),
  CountryFlagOption(flag: '🇱🇹', ru: 'Lituânia', en: 'Lithuania', code: 'LT'),
  CountryFlagOption(flag: '🇪🇪', ru: 'Estônia', en: 'Estonia', code: 'EE'),
  CountryFlagOption(flag: '🇫🇮', ru: 'Finlândia', en: 'Finland', code: 'FI'),
  CountryFlagOption(flag: '🇸🇪', ru: 'Suécia', en: 'Sweden', code: 'SE'),
  CountryFlagOption(flag: '🇳🇴', ru: 'Noruega', en: 'Norway', code: 'NO'),
  CountryFlagOption(flag: '🇳🇱', ru: 'Países Baixos', en: 'Netherlands', code: 'NL'),
  CountryFlagOption(flag: '🇨🇭', ru: 'Suíça', en: 'Switzerland', code: 'CH'),
  CountryFlagOption(flag: '🇦🇹', ru: 'Áustria', en: 'Austria', code: 'AT'),
  CountryFlagOption(flag: '🇨🇿', ru: 'Tchéquia', en: 'Czechia', code: 'CZ'),
  CountryFlagOption(flag: '🇷🇸', ru: 'Sérvia', en: 'Serbia', code: 'RS'),
  CountryFlagOption(flag: '🇵🇹', ru: 'Portugal', en: 'Portugal', code: 'PT'),
  CountryFlagOption(flag: '🇬🇷', ru: 'Grécia', en: 'Greece', code: 'GR'),
  CountryFlagOption(flag: '🇮🇱', ru: 'Israel', en: 'Israel', code: 'IL'),
  CountryFlagOption(flag: '🇦🇪', ru: 'Emirados Árabes Unidos', en: 'UAE', code: 'AE'),
  CountryFlagOption(flag: '🇹🇭', ru: 'Tailândia', en: 'Thailand', code: 'TH'),
  CountryFlagOption(flag: '🇻🇳', ru: 'Vietnã', en: 'Vietnam', code: 'VN'),
  CountryFlagOption(flag: '🇮🇳', ru: 'Índia', en: 'India', code: 'IN'),
  CountryFlagOption(flag: '🇮🇩', ru: 'Indonésia', en: 'Indonesia', code: 'ID'),
  CountryFlagOption(flag: '🇨🇦', ru: 'Canadá', en: 'Canada', code: 'CA'),
  CountryFlagOption(flag: '🇧🇷', ru: 'Brasil', en: 'Brazil', code: 'BR'),
  CountryFlagOption(flag: '🇦🇷', ru: 'Argentina', en: 'Argentina', code: 'AR'),
  CountryFlagOption(flag: '🇲🇽', ru: 'México', en: 'Mexico', code: 'MX'),
  CountryFlagOption(flag: '🇦🇺', ru: 'Austrália', en: 'Australia', code: 'AU'),
  CountryFlagOption(flag: '🇹🇼', ru: 'Taiwan', en: 'Taiwan', code: 'TW'),
];

void insertFlagAtCursor(
  TextEditingController ctrl,
  String flag, {
  int? maxLength,
}) {
  final text = ctrl.text;
  final sel = ctrl.selection;
  final start = sel.isValid && sel.start >= 0 && sel.start <= text.length ? sel.start : text.length;
  final end = sel.isValid && sel.end >= start && sel.end <= text.length ? sel.end : start;
  final next = text.replaceRange(start, end, flag);
  if (maxLength != null && maxLength >= 0 && next.characters.length > maxLength) {
    return;
  }
  ctrl.value = TextEditingValue(
    text: next,
    selection: TextSelection.collapsed(offset: start + flag.length),
  );
}

Future<void> showCountryFlagPicker(
  BuildContext context,
  TextEditingController controller, {
  int? maxLength,
}) async {
  var query = '';
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final q = query.trim().toLowerCase();
        final filtered = q.isEmpty
            ? kCountryFlags
            : kCountryFlags
                .where(
                  (c) =>
                      c.ru.toLowerCase().contains(q) ||
                      c.en.toLowerCase().contains(q) ||
                      c.code.toLowerCase().contains(q) ||
                      c.flag.contains(q),
                )
                .toList();
        return AlertDialog(
          title: Text(tr('Escolher bandeira do país')),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420, maxHeight: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: tr('Buscar país…'),
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                    isDense: true,
                  ),
                  onChanged: (v) => setDialogState(() => query = v),
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final c in filtered)
                          ActionChip(
                            onPressed: () {
                              insertFlagAtCursor(
                                controller,
                                c.flag,
                                maxLength: maxLength,
                              );
                              Navigator.of(ctx).pop();
                            },
                            label: Text(
                              '${c.flag} ${c.code}',
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontFamilyFallback: polyFontFallback,
                              ),
                            ),
                            tooltip: c.label,
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(tr('Cancelar')),
            ),
          ],
        );
      },
    ),
  );
}

class CountryFlagSuffixButton extends StatelessWidget {
  const CountryFlagSuffixButton({
    super.key,
    required this.controller,
    this.maxLength,
  });

  final TextEditingController controller;
  final int? maxLength;

  @override
  Widget build(BuildContext context) {
    final effectiveMaxLength =
        maxLength ?? context.findAncestorWidgetOfExactType<TextField>()?.maxLength;
    return IconButton(
      tooltip: tr('Adicionar bandeira do país'),
      onPressed: () => showCountryFlagPicker(
        context,
        controller,
        maxLength: effectiveMaxLength,
      ),
      icon: const Icon(Icons.flag_outlined, size: 20),
    );
  }
}
