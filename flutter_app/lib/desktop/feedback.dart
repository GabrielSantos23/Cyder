// Feedback goes to the app's page on GitHub, already filled with the version.
import 'dart:io' show Platform;

import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../i18n.dart';

Uri feedbackUri(String version, String system) => Uri.https(
      'github.com',
      '/GabrielSantos23/Waveform/issues/new',
      {'body': '\n\n---\nWaveform $version · $system'},
    );

/// Opens a new issue in the browser; returns the message to show when it can't.
Future<String?> openFeedback() async {
  final info = await PackageInfo.fromPlatform();
  final opened = await launchUrl(
    feedbackUri(info.version, Platform.operatingSystemVersion),
    mode: LaunchMode.externalApplication,
  );
  return opened ? null : tr('Não foi possível abrir o navegador');
}
