import 'dart:async';

import 'package:flutter/material.dart';
import 'poly_liquid_loader.dart' show PolyLiquidLoader;
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'avatar.dart' show PolyStarburstMark;
import 'brand_icons.dart';
import 'country_flag_picker.dart';
import 'desktop/desktop_qr_login_dialog.dart';
import 'desktop/desktop_window_chrome.dart';
import 'flow_surface.dart'
    show FlowPlasmaTarget, FlowSurfaceCanvas, FlowSurfaceMode;
import 'i18n.dart';

const FlowPlasmaTarget _authPlasmaTarget = FlowPlasmaTarget(
  centerX: 0.88,
  centerY: 0.36,
  spread: 0.88,
  intensity: 0.94,
  paletteMix: 0.0,
  safeLeftPx: 0.0,
  minSafeLeft: 0.48,
  maxSafeLeft: 0.62,
);

class AuthPage extends StatefulWidget {
  const AuthPage({super.key, this.skipIntro = false});

  final bool skipIntro;

  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {

  // Telegram
  Timer? _tgTimer;
  bool _tgBusy = false;

  // Method: 0 = email, 1 = login. E-mail only when the server can send mail.
  int _method = 1;
  bool _mail = false;
  // Email login
  final _emailCtrl = TextEditingController();
  final _emailCodeCtrl = TextEditingController();
  bool _emailBusy = false;
  bool _emailCodeSent = false;
  int _emailCooldown = 0;
  Timer? _emailTimer;

  // Login / Register
  int _loginTab = 0; // 0 = login, 1 = register
  final _loginCtrl = TextEditingController();
  final _loginPassCtrl = TextEditingController();
  final _regUserCtrl = TextEditingController();
  final _regPassCtrl = TextEditingController();
  final _regPass2Ctrl = TextEditingController();
  bool _loginBusy = false;
  bool _regBusy = false;

  // Reset password
  bool _showReset = false;
  final _resetEmailCtrl = TextEditingController();
  final _resetCodeCtrl = TextEditingController();
  final _resetPassCtrl = TextEditingController();
  bool _resetBusy = false;
  bool _resetCodeSent = false;
  int _resetCooldown = 0;
  Timer? _resetTimer;

  // Password visibility
  bool _showPass = false;
  bool _showRegPass = false;
  bool _showRegPass2 = false;
  bool _showResetPass = false;

  String get _deviceName {
    return 'Windows';
  }

  @override
  void initState() {
    super.initState();
    Api.instance.authMethods().then((m) {
      if (!mounted) return;
      setState(() {
        _mail = m['email'] == true;
      });
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _tgTimer?.cancel();
    _emailTimer?.cancel();
    _resetTimer?.cancel();
    _emailCtrl.dispose();
    _emailCodeCtrl.dispose();
    _loginCtrl.dispose();
    _loginPassCtrl.dispose();
    _regUserCtrl.dispose();
    _regPassCtrl.dispose();
    _regPass2Ctrl.dispose();
    _resetEmailCtrl.dispose();
    _resetCodeCtrl.dispose();
    _resetPassCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _telegramLogin() async {
    if (_tgBusy) return;
    setState(() => _tgBusy = true);
    try {
      final attempt = await Api.instance.telegramStart(_deviceName);
      if (!mounted) return;
      if (!Api.isValidTelegramAuthUrl(attempt.link)) {
        throw ApiException('bad_link');
      }
      await launchUrl(Uri.parse(attempt.link), mode: LaunchMode.externalApplication);
      if (!mounted) return;
      _showTgDialog(attempt);
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack(tr('Algo deu errado — tente de novo'));
    } finally {
      if (mounted) setState(() => _tgBusy = false);
    }
  }

  void _showTgDialog(TgAttempt attempt) {
    _tgTimer?.cancel();
    var closed = false;
    var inFlight = false;
    BuildContext? dialogCtx;

    void cancelPolling() {
      closed = true;
      _tgTimer?.cancel();
      _tgTimer = null;
    }

    _tgTimer = Timer.periodic(const Duration(seconds: 2), (t) async {
      if (closed || !mounted) {
        t.cancel();
        return;
      }
      if (inFlight) return;
      inFlight = true;
      try {
        final status = await Api.instance.telegramPoll(attempt);
        if (closed || !mounted) {
          t.cancel();
          return;
        }
        if (status == 'pending') return;
        cancelPolling();
        if (dialogCtx != null && dialogCtx!.mounted) {
          Navigator.of(dialogCtx!).pop();
        } else if (mounted) {
          Navigator.of(context, rootNavigator: true).maybePop();
        }
        if (status == 'ok') {
          // app switches itself
        } else if (status == 'denied') {
          _snack(tr('Login cancelado'));
        } else if (status == 'expired') {
          _snack(tr('O tempo acabou, tente de novo'));
        } else if (status == 'telegram_taken') {
          _snack(tr('Este Telegram já está vinculado a outra conta'));
        } else if (status == 'too_many_accounts') {
          _snack(tr('Muitas contas já foram criadas nesta rede. Entre na sua ou tente mais tarde'));
        }
      } catch (_) {
        // ignore poll errors
      } finally {
        inFlight = false;
      }
    });

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        dialogCtx = ctx;
        return PopScope(
          canPop: true,
          onPopInvokedWithResult: (_, _) => cancelPolling(),
          child: AlertDialog(
            scrollable: true,
            title: Text(tr('Código de confirmação')),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  attempt.confirm,
                  style: Theme.of(ctx).textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 8),
                ),
              ),
              const SizedBox(height: 12),
              Text(tr('Toque em “Sim” no bot se o código for o mesmo'), textAlign: TextAlign.center, style: Theme.of(ctx).textTheme.bodySmall),
              const SizedBox(height: 16),
              const PolyLiquidLoader(),
            ]),
            actions: [
              TextButton(
                onPressed: () {
                  cancelPolling();
                  Navigator.of(ctx).pop();
                },
                child: Text(tr('Cancelar')),
              ),
            ],
          ),
        );
      },
    ).whenComplete(cancelPolling);
  }

  Future<void> _emailStart() async {
    if (_emailBusy) return;
    final email = _emailCtrl.text.trim();
    if (email.isEmpty) return;
    setState(() => _emailBusy = true);
    try {
      await Api.instance.emailStart(email, 'login');
      if (!mounted) return;
      setState(() {
        _emailCodeSent = true;
        _emailCooldown = 60;
      });
      _emailTimer?.cancel();
      _emailTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        setState(() {
          if (_emailCooldown > 0) _emailCooldown--;
          if (_emailCooldown == 0) t.cancel();
        });
      });
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack(tr('Algo deu errado — tente de novo'));
    } finally {
      if (mounted) setState(() => _emailBusy = false);
    }
  }

  Future<void> _emailVerify() async {
    if (_emailBusy) return;
    final email = _emailCtrl.text.trim();
    final code = _emailCodeCtrl.text.trim();
    if (email.isEmpty || code.isEmpty) return;
    setState(() => _emailBusy = true);
    try {
      await Api.instance.emailVerify(email, code, _deviceName);
      // app switches itself
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack(tr('Algo deu errado — tente de novo'));
    } finally {
      if (mounted) setState(() => _emailBusy = false);
    }
  }

  Future<void> _login() async {
    if (_loginBusy) return;
    var login = _loginCtrl.text.trim();
    if (login.startsWith('@')) {
      login = login.replaceFirst(RegExp(r'^@+'), '');
    }
    final pass = _loginPassCtrl.text;
    if (login.isEmpty || pass.isEmpty) return;
    setState(() => _loginBusy = true);
    try {
      await Api.instance.login(login, pass, _deviceName);
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack(tr('Algo deu errado — tente de novo'));
    } finally {
      if (mounted) setState(() => _loginBusy = false);
    }
  }

  Future<void> _register() async {
    if (_regBusy) return;
    final user = _regUserCtrl.text.trim().replaceFirst(RegExp(r'^@+'), '');
    final pass = _regPassCtrl.text;
    final pass2 = _regPass2Ctrl.text;
    if (user.isEmpty || pass.isEmpty || pass2.isEmpty) return;
    if (pass != pass2) {
      _snack(tr('As senhas não coincidem'));
      return;
    }
    setState(() => _regBusy = true);
    try {
      await Api.instance.register(user, pass, _deviceName);
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack(tr('Algo deu errado — tente de novo'));
    } finally {
      if (mounted) setState(() => _regBusy = false);
    }
  }

  Future<void> _resetStart() async {
    if (_resetBusy) return;
    final email = _resetEmailCtrl.text.trim();
    if (email.isEmpty) return;
    setState(() => _resetBusy = true);
    try {
      await Api.instance.emailStart(email, 'reset');
      if (!mounted) return;
      setState(() {
        _resetCodeSent = true;
        _resetCooldown = 60;
      });
      _resetTimer?.cancel();
      _resetTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        setState(() {
          if (_resetCooldown > 0) _resetCooldown--;
          if (_resetCooldown == 0) t.cancel();
        });
      });
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack(tr('Algo deu errado — tente de novo'));
    } finally {
      if (mounted) setState(() => _resetBusy = false);
    }
  }

  Future<void> _resetVerify() async {
    if (_resetBusy) return;
    final email = _resetEmailCtrl.text.trim();
    final code = _resetCodeCtrl.text.trim();
    final pass = _resetPassCtrl.text;
    if (email.isEmpty || code.isEmpty || pass.isEmpty) return;
    setState(() => _resetBusy = true);
    try {
      await Api.instance.resetPassword(email, code, pass, _deviceName);
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack(tr('Algo deu errado — tente de novo'));
    } finally {
      if (mounted) setState(() => _resetBusy = false);
    }
  }

  InputDecoration _glassInputDecoration(
    ColorScheme cs,
    bool isDark, {
    required String label,
    String? hint,
    Widget? suffixIcon,
  }) {
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    final fill = isDark
        ? Colors.white.withValues(alpha: 0.038)
        : const Color(0xFFF7F6F2);
    final borderColor = ink.withValues(alpha: 0.12);
    final focusColor = ink.withValues(alpha: 0.36);
    return InputDecoration(
      labelText: label,
      hintText: hint,
      filled: true,
      fillColor: fill,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      labelStyle: TextStyle(
        fontFamily: 'Onest',
        color: ink.withValues(alpha: 0.44),
        fontSize: 13.2,
      ),
      floatingLabelStyle: TextStyle(
        fontFamily: 'Onest',
        color: ink.withValues(alpha: 0.72),
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: borderColor, width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: focusColor, width: 1.2),
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: borderColor, width: 1),
      ),
      suffixIcon: suffixIcon,
    );
  }

  ButtonStyle _primaryPillStyle(bool isDark, double btnHeight) {
    return FilledButton.styleFrom(
      backgroundColor: isDark ? Colors.white : const Color(0xFF101012),
      foregroundColor: isDark ? Colors.black : Colors.white,
      disabledBackgroundColor: isDark
          ? Colors.white.withValues(alpha: 0.25)
          : const Color(0xFF101012).withValues(alpha: 0.25),
      disabledForegroundColor: isDark
          ? Colors.black.withValues(alpha: 0.6)
          : Colors.white.withValues(alpha: 0.7),
      minimumSize: Size(0, btnHeight),
      elevation: 0,
      shape: const StadiumBorder(),
      textStyle: const TextStyle(
        fontFamily: 'Onest',
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
      ),
    );
  }

  ButtonStyle _secondaryPillStyle(bool isDark, double btnHeight) {
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    return FilledButton.styleFrom(
      backgroundColor: ink.withValues(alpha: isDark ? 0.055 : 0.045),
      foregroundColor: ink.withValues(alpha: 0.90),
      disabledBackgroundColor: ink.withValues(alpha: 0.03),
      disabledForegroundColor: ink.withValues(alpha: 0.36),
      minimumSize: Size(0, btnHeight),
      elevation: 0,
      side: BorderSide(color: ink.withValues(alpha: 0.12), width: 1),
      shape: const StadiumBorder(),
      textStyle: const TextStyle(
        fontFamily: 'Onest',
        fontSize: 13.2,
        fontWeight: FontWeight.w500,
      ),
    );
  }

  Widget _buildPillSwitch({
    required ColorScheme cs,
    required bool isDark,
    required int selected,
    required List<String> labels,
    required ValueChanged<int> onChanged,
  }) {
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: ink.withValues(alpha: 0.10), width: 1),
        ),
      ),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0) const SizedBox(width: 22),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(i),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 160),
                        curve: Curves.easeOutCubic,
                        style: TextStyle(
                          fontFamily: 'Onest',
                          fontSize: 13.5,
                          fontWeight:
                              selected == i ? FontWeight.w600 : FontWeight.w500,
                          color: selected == i
                              ? ink
                              : ink.withValues(alpha: 0.44),
                        ),
                        child: Text(labels[i], maxLines: 1),
                      ),
                    ),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      height: 2,
                      width: selected == i ? 42 : 0,
                      decoration: BoxDecoration(
                        color: ink,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQuickAuthRow(ColorScheme cs, bool isDark, bool veryShortH) {
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    final btnBg = ink.withValues(alpha: isDark ? 0.045 : 0.04);
    final btnBorder = ink.withValues(alpha: 0.11);

    Widget quickBtn({
      required VoidCallback? onTap,
      required Widget icon,
      required String label,
    }) {
      return Material(
        color: btnBg,
        shape: StadiumBorder(side: BorderSide(color: btnBorder, width: 1)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          hoverColor: ink.withValues(alpha: 0.06),
          child: SizedBox(
            height: veryShortH ? 38 : 40,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  icon,
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Onest',
                        fontSize: 12.8,
                        fontWeight: FontWeight.w500,
                        color: ink.withValues(alpha: 0.88),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final buttons = <Widget>[
      quickBtn(
        onTap: _tgBusy ? null : _telegramLogin,
        icon: _tgBusy
            ? const SizedBox(
                width: 16,
                height: 16,
                child: PolyLiquidLoader(strokeWidth: 2),
              )
            : ColorFiltered(
                colorFilter: ColorFilter.mode(
                  ink.withValues(alpha: 0.88),
                  BlendMode.srcIn,
                ),
                child: const TelegramBrandIcon(size: 16, badge: false),
              ),
        label: _tgBusy ? tr('Conectando…') : 'Telegram',
      ),
      quickBtn(
          onTap: () => showDesktopQrLoginDialog(context),
          icon: Icon(
            Icons.qr_code_2_rounded,
            size: 17,
            color: ink.withValues(alpha: 0.86),
          ),
          label: tr('Por QR'),
        ),
    ];

    if (buttons.length == 1) return buttons.first;
    return Row(
      children: [
        for (var i = 0; i < buttons.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(child: buttons[i]),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ts = Theme.of(context).textTheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mq = MediaQuery.of(context);
    final narrowW = mq.size.width < 360;
    final shortH = mq.size.height < 640 || mq.viewInsets.bottom > 80;
    final veryShortH = mq.size.height < 480;
    final hPad = narrowW ? 14.0 : 22.0;
    final vPad = veryShortH ? 12.0 : (shortH ? 18.0 : 28.0);

    final ink = isDark ? Colors.white : const Color(0xFF101012);
    final bgBase = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
    final cardSurface = isDark
        ? const Color(0xFF050506).withValues(alpha: 0.94)
        : Colors.white.withValues(alpha: 0.95);
    final cardBorder = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : const Color(0xFF101012).withValues(alpha: 0.11);

    final scaffold = Scaffold(
      backgroundColor: bgBase,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Live GPU Flow Surface halftone dot-matrix plasma on the side flank
          Positioned.fill(
            child: IgnorePointer(
              child: FlowSurfaceCanvas(
                mode: FlowSurfaceMode.halftoneWave,
                isLight: !isDark,
                plasmaTarget: _authPlasmaTarget,
              ),
            ),
          ),

          // 2. Centered Flow Surface monochrome auth card
          SafeArea(
            child: Stack(
              children: [
                Padding(
                  padding: EdgeInsets.only(top: 32.0),
                  child: Center(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 404),
                        child: Container(
                      padding: EdgeInsets.fromLTRB(
                        narrowW ? 20 : 28,
                        veryShortH ? 20 : 28,
                        narrowW ? 20 : 28,
                        veryShortH ? 18 : 24,
                      ),
                      decoration: BoxDecoration(
                        color: cardSurface,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: cardBorder, width: 1),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: isDark ? 0.74 : 0.10,
                            ),
                            blurRadius: 48,
                            offset: const Offset(0, 20),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // User's real Waveform Starburst Logo
                          Center(
                            child: PolyStarburstMark(
                              size: veryShortH ? 34 : 40,
                              color: ink,
                            ),
                          ),
                          SizedBox(height: veryShortH ? 8 : 11),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              'Waveform',
                              style: TextStyle(
                                fontFamily: 'Onest',
                                fontSize: 21,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.45,
                                color: ink,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            tr('Curtidas, playlists e «Minha Onda» em todos os dispositivos'),
                            style: TextStyle(
                              fontFamily: 'Onest',
                              fontSize: 12.2,
                              color: ink.withValues(alpha: 0.48),
                              height: 1.38,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          SizedBox(height: veryShortH ? 14 : 20),

                          // Primary auth form (Login / Cadastro or E-mail)
                          if (_mail) ...[
                            _buildPillSwitch(
                              cs: cs,
                              isDark: isDark,
                              selected: _method,
                              labels: [tr('E-mail'), tr('Usuário')],
                              onChanged: (v) => setState(() => _method = v),
                            ),
                            const SizedBox(height: 14),
                          ],
                          if (_mail && _method == 0)
                            ..._buildEmailSection(cs, ts, isDark, veryShortH)
                          else
                            ..._buildLoginSection(cs, ts, isDark, veryShortH),

                          SizedBox(height: veryShortH ? 14 : 18),
                          Row(
                            children: [
                              Expanded(
                                child: Divider(
                                  height: 1,
                                  color: ink.withValues(alpha: 0.08),
                                ),
                              ),
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 12),
                                child: Text(
                                  tr('ou rapidamente por'),
                                  style: TextStyle(
                                    fontFamily: 'Onest',
                                    fontSize: 11.2,
                                    color: ink.withValues(alpha: 0.40),
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Divider(
                                  height: 1,
                                  color: ink.withValues(alpha: 0.08),
                                ),
                              ),
                            ],
                          ),
                          SizedBox(height: veryShortH ? 10 : 13),
                          _buildQuickAuthRow(cs, isDark, veryShortH),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
        ],
      ),
    );


    return DesktopWindowFrame(exitOnClose: true, child: scaffold);
  }

  List<Widget> _buildEmailSection(ColorScheme cs, TextTheme ts, bool isDark, bool veryShortH) {
    final btnHeight = veryShortH ? 40.0 : 44.0;
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    return [
      TextField(
        controller: _emailCtrl,
        decoration: _glassInputDecoration(cs, isDark, label: tr('E-mail')),
        keyboardType: TextInputType.emailAddress,
      ),
      const SizedBox(height: 10),
      LayoutBuilder(builder: (context, c) {
        final stackBtns = _emailCodeSent && c.maxWidth < 300;
        final getBtn = FilledButton(
          onPressed: _emailBusy ? null : _emailStart,
          style: _secondaryPillStyle(isDark, btnHeight),
          child: _emailBusy
              ? const SizedBox(width: 18, height: 18, child: PolyLiquidLoader(strokeWidth: 2))
              : Text(tr('Receber código'), maxLines: 1, overflow: TextOverflow.ellipsis),
        );
        if (!_emailCodeSent) return getBtn;
        final resendBtn = FilledButton(
          onPressed: _emailCooldown > 0 || _emailBusy ? null : _emailStart,
          style: _secondaryPillStyle(isDark, btnHeight),
          child: Text(_emailCooldown > 0 ? '$_emailCooldown ${tr('s')}' : tr('Enviar de novo'), maxLines: 1, overflow: TextOverflow.ellipsis),
        );
        if (stackBtns) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            getBtn,
            const SizedBox(height: 8),
            resendBtn,
          ]);
        }
        return Row(children: [
          Expanded(child: getBtn),
          const SizedBox(width: 8),
          Expanded(child: resendBtn),
        ]);
      }),
      if (_emailCodeSent) ...[
        const SizedBox(height: 10),
        TextField(
          controller: _emailCodeCtrl,
          decoration: _glassInputDecoration(cs, isDark, label: tr('Código')),
          keyboardType: TextInputType.number,
          autofocus: true,
          maxLength: 6,
          onSubmitted: (_) => _emailVerify(),
        ),
        const SizedBox(height: 10),
        FilledButton(
          onPressed: _emailBusy ? null : _emailVerify,
          style: _primaryPillStyle(isDark, btnHeight),
          child: _emailBusy
              ? const SizedBox(width: 18, height: 18, child: PolyLiquidLoader(strokeWidth: 2))
              : Text(tr('Entrar')),
        ),
      ],
      const SizedBox(height: 8),
      Text(
        tr('Não tem conta? Ela é criada automaticamente'),
        style: TextStyle(
          fontFamily: 'Onest',
          fontSize: 12,
          color: ink.withValues(alpha: 0.44),
        ),
        textAlign: TextAlign.center,
      ),
    ];
  }

  List<Widget> _buildLoginSection(ColorScheme cs, TextTheme ts, bool isDark, bool veryShortH) {
    final btnHeight = veryShortH ? 40.0 : 44.0;
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    return [
      _buildPillSwitch(
        cs: cs,
        isDark: isDark,
        selected: _loginTab,
        labels: [tr('Login'), tr('Cadastro')],
        onChanged: (v) => setState(() => _loginTab = v),
      ),
      SizedBox(height: veryShortH ? 12 : 16),
      if (_loginTab == 0) ...[
        if (_showReset) ...[
          TextField(
            controller: _resetEmailCtrl,
            decoration: _glassInputDecoration(cs, isDark, label: tr('E-mail')),
            keyboardType: TextInputType.emailAddress,
          ),
          const SizedBox(height: 10),
          FilledButton(
            onPressed: _resetBusy ? null : _resetStart,
            style: _secondaryPillStyle(isDark, btnHeight),
            child: _resetBusy
                ? const SizedBox(width: 18, height: 18, child: PolyLiquidLoader(strokeWidth: 2))
                : Text(tr('Receber código')),
          ),
          if (_resetCodeSent) ...[
            const SizedBox(height: 10),
            TextField(
              controller: _resetCodeCtrl,
              decoration: _glassInputDecoration(cs, isDark, label: tr('Código')),
              keyboardType: TextInputType.number,
              autofocus: true,
              maxLength: 6,
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _resetPassCtrl,
              decoration: _glassInputDecoration(
                cs,
                isDark,
                label: tr('Nova senha'),
                suffixIcon: IconButton(
                  icon: Icon(_showResetPass ? Icons.visibility_rounded : Icons.visibility_off_rounded, size: 18, color: ink.withValues(alpha: 0.46)),
                  onPressed: () => setState(() => _showResetPass = !_showResetPass),
                ),
              ),
              obscureText: !_showResetPass,
              onSubmitted: (_) => _resetVerify(),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _resetBusy ? null : _resetVerify,
              style: _primaryPillStyle(isDark, btnHeight),
              child: _resetBusy
                  ? const SizedBox(width: 18, height: 18, child: PolyLiquidLoader(strokeWidth: 2))
                  : Text(tr('Alterar senha')),
            ),
          ],
          const SizedBox(height: 6),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: ink.withValues(alpha: 0.54),
            ),
            onPressed: () => setState(() => _showReset = false),
            child: Text(tr('Cancelar')),
          ),
        ] else ...[
          TextField(
            controller: _loginCtrl,
            textInputAction: TextInputAction.next,
            decoration: _glassInputDecoration(cs, isDark, label: tr('Usuário ou e-mail')),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _loginPassCtrl,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _login(),
            decoration: _glassInputDecoration(
              cs,
              isDark,
              label: tr('Senha'),
              suffixIcon: IconButton(
                icon: Icon(_showPass ? Icons.visibility_rounded : Icons.visibility_off_rounded, size: 18, color: ink.withValues(alpha: 0.46)),
                onPressed: () => setState(() => _showPass = !_showPass),
              ),
            ),
            obscureText: !_showPass,
          ),
          if (_mail)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: ink.withValues(alpha: 0.56),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                ),
                onPressed: () => setState(() => _showReset = true),
                child: Text(tr('Esqueceu a senha?'), style: const TextStyle(fontSize: 12.2)),
              ),
            )
          else
            const SizedBox(height: 14),
          FilledButton(
            onPressed: _loginBusy ? null : _login,
            style: _primaryPillStyle(isDark, btnHeight),
            child: _loginBusy
                ? const SizedBox(width: 18, height: 18, child: PolyLiquidLoader(strokeWidth: 2))
                : Text(tr('Entrar no Waveform')),
          ),
        ],
      ] else ...[
        TextField(
          controller: _regUserCtrl,
          textInputAction: TextInputAction.next,
          decoration: _glassInputDecoration(
            cs,
            isDark,
            label: tr('Nome de usuário'),
            suffixIcon: CountryFlagSuffixButton(controller: _regUserCtrl),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _regPassCtrl,
          textInputAction: TextInputAction.next,
          decoration: _glassInputDecoration(
            cs,
            isDark,
            label: tr('Senha'),
            suffixIcon: IconButton(
              icon: Icon(_showRegPass ? Icons.visibility_rounded : Icons.visibility_off_rounded, size: 18, color: ink.withValues(alpha: 0.46)),
              onPressed: () => setState(() => _showRegPass = !_showRegPass),
            ),
          ),
          obscureText: !_showRegPass,
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _regPass2Ctrl,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _register(),
          decoration: _glassInputDecoration(
            cs,
            isDark,
            label: tr('Repita a senha'),
            suffixIcon: IconButton(
              icon: Icon(_showRegPass2 ? Icons.visibility_rounded : Icons.visibility_off_rounded, size: 18, color: ink.withValues(alpha: 0.46)),
              onPressed: () => setState(() => _showRegPass2 = !_showRegPass2),
            ),
          ),
          obscureText: !_showRegPass2,
        ),
        const SizedBox(height: 14),
        FilledButton(
          onPressed: _regBusy ? null : _register,
          style: _primaryPillStyle(isDark, btnHeight),
          child: _regBusy
              ? const SizedBox(width: 18, height: 18, child: PolyLiquidLoader(strokeWidth: 2))
              : Text(tr('Criar conta')),
        ),
      ],
    ];
  }
}
