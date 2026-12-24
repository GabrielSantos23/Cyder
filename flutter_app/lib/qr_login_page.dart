// «Login por QR»: this device is already signed in. The user types the one-time code
// shown on another device, checks its 4 digits and confirms.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'poly_liquid_loader.dart' show PolyLiquidLoader;

import 'api.dart';
import 'confirm_dialog.dart';
import 'i18n.dart';
import 'responsive.dart';

class QrLoginPage extends StatefulWidget {
  const QrLoginPage({super.key});

  @override
  State<QrLoginPage> createState() => _QrLoginPageState();
}

class _QrLoginPageState extends State<QrLoginPage> {
  /// Manual-entry fallback: the code is base64url-ish, 8–32 chars.
  static final RegExp _codeRe = RegExp(r'^[A-Za-z0-9_\-]{8,32}$');

  final _digits = TextEditingController();
  final _codeCtrl = TextEditingController();

  /// 'scan' (typed code) → 'confirm' (check the digits) → 'done'.
  String _phase = 'scan';
  bool _busy = false;
  String? _error;
  String? _code; // the one-time code: scanned from the QR or typed in
  String? _device; // the device name from the server

  @override
  void dispose() {
    _digits.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  /// Stop the camera and ask the server what is asking to sign in.
  Future<void> _found(String code) async {
    setState(() {
      _busy = true;
      _error = null;
      _code = code;
    });
    try {
      final r = await Api.instance.qrPeek(code);
      if (!mounted) return;
      setState(() {
        _device = r['device'] as String?;
        _phase = 'confirm';
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = tr('Não deu certo — verifique a internet'));
    } finally {
      if (mounted && _busy) {
        setState(() => _busy = false);
      }
    }
  }

  void _checkManual() {
    final code = _codeCtrl.text.trim();
    if (!_codeRe.hasMatch(code)) {
      setState(() => _error = tr('Código: 8–32 caracteres, letras latinas, números, _ e -'));
      return;
    }
    _found(code);
  }

  Future<void> _confirmTap() async {
    final digits = _digits.text.trim();
    if (_busy || _code == null || digits.length != 4) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Api.instance.qrConfirm(_code!, digits);
      if (!mounted) return;
      setState(() => _phase = 'done');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = tr('Não deu certo — verifique a internet'));
    } finally {
      if (mounted && _busy) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _denyTap() async {
    if (_busy || _code == null) return;
    if (!await showPolyConfirmDialog(
      context,
      title: tr('Recusar o login?'),
      message: tr('A solicitação de login do outro dispositivo será cancelada.'),
    )) {
      return;
    }
    if (!mounted || _busy || _code == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    var denied = false;
    try {
      await Api.instance.qrDeny(_code!);
      denied = true;
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = tr('Não deu certo — verifique a internet'));
    } finally {
      if (mounted && _busy) {
        setState(() => _busy = false);
      }
    }
    if (!denied || !mounted) return;
    Navigator.of(context).pop();
  }

  void _rescan() {
    setState(() {
      _phase = 'scan';
      _busy = false;
      _error = null;
      _code = null;
      _device = null;
      _digits.clear();
      _codeCtrl.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final layout = ScreenLayout.of(context);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: layout.isSplitOrShort ? 46 : null,
        title: Text(tr('Login por QR')),
      ),
      body: SafeArea(
        child: switch (_phase) {
          'scan' => _manualView(layout),
          'confirm' => _confirmView(cs, layout),
          _ => _doneView(cs, layout),
        },
      ),
    );
  }

  Widget _manualView(ScreenLayout layout) {
    final cs = Theme.of(context).colorScheme;
    final valid = _codeRe.hasMatch(_codeCtrl.text.trim());
    final vPad = layout.isSplitOrShort ? 14.0 : 24.0;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: layout.horizontalPadding, vertical: vPad),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(tr('Digitar o código manualmente'), style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(
                tr('O código aparece abaixo do QR na tela do dispositivo'),
                style: TextStyle(color: cs.onSurfaceVariant),
              ),
              SizedBox(height: layout.isSplitOrShort ? 14 : 24),
              TextField(
                controller: _codeCtrl,
                enabled: !_busy,
                maxLength: 32,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: InputDecoration(
                  labelText: tr('Código'),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(28)),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: valid && !_busy ? _checkManual : null,
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
                ),
                child: Text(tr('Verificar')),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: cs.error), textAlign: TextAlign.center),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _confirmView(ColorScheme cs, ScreenLayout layout) {
    final title = _device != null
        ? tr('O dispositivo «{name}» está pedindo login').replaceAll('{name}', _device!)
        : tr('Um dispositivo está pedindo login');
    final compactV = layout.isSplitOrShort || layout.isVeryShort;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: layout.horizontalPadding,
            vertical: compactV ? 12 : 24,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!compactV) const SizedBox(height: 12),
              Center(child: Icon(Icons.qr_code_scanner_rounded, size: compactV ? 40 : 56)),
              SizedBox(height: compactV ? 10 : 16),
              Center(
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              SizedBox(height: compactV ? 12 : 24),
              Text(
                tr('Digite os 4 números da tela do outro dispositivo'),
                textAlign: TextAlign.center,
                style: TextStyle(color: cs.onSurfaceVariant),
              ),
              SizedBox(height: compactV ? 12 : 16),
              Center(
                child: SizedBox(
                  width: math.min(168, layout.width - layout.horizontalPadding * 2),
                  child: TextField(
                    controller: _digits,
                    autofocus: true,
                    enabled: !_busy,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    maxLength: 4,
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(fontSize: compactV ? 20 : 24, letterSpacing: 8),
                    decoration: InputDecoration(
                      contentPadding: EdgeInsets.symmetric(vertical: compactV ? 10 : 14, horizontal: 12),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(28)),
                      counterText: '',
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (_busy)
                const Center(child: Padding(padding: EdgeInsets.all(8), child: PolyLiquidLoader()))
              else if (_error != null)
                Center(child: Text(_error!, style: TextStyle(color: cs.error), textAlign: TextAlign.center)),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: _digits.text.trim().length == 4 ? _confirmTap : null,
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
                  padding: EdgeInsets.symmetric(vertical: compactV ? 11 : 14),
                ),
                child: Text(_busy ? tr('Verificando…') : tr('Confirmar')),
              ),
              const SizedBox(height: 6),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: _busy ? null : _denyTap,
                    child: Text(tr('Recusar')),
                  ),
                  TextButton(
                    onPressed: _busy ? null : _rescan,
                    child: Text(tr('Ler novamente')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _doneView(ColorScheme cs, ScreenLayout layout) {
    final compactV = layout.isSplitOrShort || layout.isVeryShort;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: layout.horizontalPadding,
            vertical: compactV ? 16 : 24,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: Icon(Icons.check_circle_rounded, size: compactV ? 48 : 64)),
              SizedBox(height: compactV ? 10 : 16),
              Center(
                child: Text(
                  tr('Login confirmado'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: 8),
              Center(
                child: Text(
                  tr('O dispositivo entrou na conta'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
              ),
              SizedBox(height: compactV ? 16 : 24),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
                  padding: EdgeInsets.symmetric(vertical: compactV ? 11 : 14),
                ),
                child: Text(tr('Concluído')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
