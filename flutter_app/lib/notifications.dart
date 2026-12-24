import 'dart:async';
import 'dart:convert';
import 'dart:typed_data' show Int64List;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'api.dart' show Api, apiBase;
import 'feedback_sheet.dart' show showFeedbackSheet;
import 'i18n.dart' show appLang;
import 'main.dart' show rootContext;
import 'settings_page.dart' show hapticsOn;
import 'src/rust/api/library.dart' show getSetting, setSetting;

const _store = FlutterSecureStorage();
const _lastIdKey = 'notif_last_id_v1';

bool _notifInited = false;
int? _lastNotifAccountId;
final Map<String, String> _notifMemKv = <String, String>{};

Future<String> _resolveScopedLastIdKey() async {
  final uid = Api.instance.account.value?.id;
  if (uid != null && uid > 0) return '${_lastIdKey}_$uid';
  // Background WorkManager / FCM isolate has no in-memory Api.account; read cached user uid.
  try {
    final rawUser = await _store.read(key: 'poly_session_v1.user');
    if (rawUser != null && rawUser.isNotEmpty) {
      final decoded = jsonDecode(rawUser);
      if (decoded is Map) {
        final cachedUid = (decoded['id'] as num?)?.toInt() ?? 0;
        if (cachedUid > 0) return '${_lastIdKey}_$cachedUid';
      }
    }
  } catch (_) {}
  return _lastIdKey;
}

Future<String?> _readNotifKv(String key, {required bool allowRustFallback}) async {
  try {
    final v = await _store.read(key: key);
    if (v != null && v.isNotEmpty) {
      _notifMemKv[key] = v;
      return v;
    }
  } catch (_) {}
  final mem = _notifMemKv[key];
  if (mem != null && mem.isNotEmpty) return mem;
  if (allowRustFallback) {
    try {
      final v = await getSetting(key: key);
      if (v != null && v.isNotEmpty) {
        _notifMemKv[key] = v;
        return v;
      }
    } catch (_) {}
  }
  return null;
}

Future<void> _writeNotifKv(
  String key,
  String value, {
  required bool allowRustFallback,
}) async {
  _notifMemKv[key] = value;
  try {
    await _store.write(key: key, value: value);
  } catch (_) {}
  if (allowRustFallback) {
    try {
      await setSetting(key: key, value: value);
    } catch (_) {}
  }
}

Future<void> _clearNotifAccountState(int? prevAccountId) async {
  _notifMemKv.clear();
  try {
    await _store.delete(key: _lastIdKey);
  } catch (_) {}
  try {
      await setSetting(key: _lastIdKey, value: '');
    } catch (_) {}
  if (prevAccountId != null && prevAccountId > 0) {
    final scoped = '${_lastIdKey}_$prevAccountId';
    try {
      await _store.delete(key: scoped);
    } catch (_) {}
    try {
        await setSetting(key: scoped, value: '');
      } catch (_) {}
  }
}

/// Unread server notification count shown on the Home bell badge (`1..99+`).
final ValueNotifier<int> unreadNotifications = ValueNotifier<int>(0);

final Int64List _lobbyInviteVibration = Int64List.fromList(const [0, 45, 60, 35]);

/// Crisp double-pulse haptic feedback on incoming «Ouvir junto» lobby invites.
void triggerLobbyInviteHaptic() {
  if (!hapticsOn.value) return;
  HapticFeedback.mediumImpact();
  Future.delayed(const Duration(milliseconds: 90), () {
    if (hapticsOn.value) HapticFeedback.lightImpact();
  });
}

class InviteExceptions {
  InviteExceptions({
    this.mode = 'disallow',
    List<int>? userIds,
  }) : userIds = userIds ?? <int>[];

  /// 'disallow' («Todos os amigos, exceto…») | 'allow' («Só amigos selecionados»)
  String mode;
  List<int> userIds;

  factory InviteExceptions.fromJson(Object? raw) {
    if (raw is! Map) return InviteExceptions();
    final m = raw['mode'] == 'allow' ? 'allow' : 'disallow';
    final seen = <int>{};
    final ids = <int>[];
    final list = raw['user_ids'];
    if (list is List) {
      for (final x in list) {
        if (x is num) {
          final id = x.toInt();
          if (id > 0 && seen.add(id)) ids.add(id);
        }
      }
    }
    return InviteExceptions(mode: m, userIds: ids);
  }

  Map<String, dynamic> toJson() => {
        'mode': mode,
        'user_ids': userIds,
      };
}

class NotifyPrefs {
  NotifyPrefs({
    this.friends = true,
    this.comments = true,
    this.commentLikes = true,
    this.playlistLikes = true,
    this.updates = true,
    this.lobbyInviteNotify = true,
    this.lobbyInvitePrivacy = 'friends',
    InviteExceptions? lobbyInviteExceptions,
  }) : lobbyInviteExceptions = lobbyInviteExceptions ?? InviteExceptions();

  bool friends;
  bool comments;
  bool commentLikes;
  bool playlistLikes;
  bool updates;
  bool lobbyInviteNotify;
  String lobbyInvitePrivacy; // 'friends' | 'exceptions' | 'nobody'
  InviteExceptions lobbyInviteExceptions;

  factory NotifyPrefs.fromJson(Map<String, dynamic> j) => NotifyPrefs(
        friends: j['friends'] != false,
        comments: j['comments'] != false,
        commentLikes: j['comment_likes'] != false,
        playlistLikes: j['playlist_likes'] != false,
        updates: j['updates'] != false,
        lobbyInviteNotify: j['lobby_invite_notify'] != false,
        lobbyInvitePrivacy: const ['friends', 'exceptions', 'nobody'].contains(j['lobby_invite_privacy'])
            ? j['lobby_invite_privacy'] as String
            : 'friends',
        lobbyInviteExceptions: InviteExceptions.fromJson(j['lobby_invite_exceptions']),
      );

  Map<String, dynamic> toJson() => {
        'friends': friends,
        'comments': comments,
        'comment_likes': commentLikes,
        'playlist_likes': playlistLikes,
        'updates': updates,
        'lobby_invite_notify': lobbyInviteNotify,
        'lobby_invite_privacy': lobbyInvitePrivacy,
        'lobby_invite_exceptions': lobbyInviteExceptions.toJson(),
      };
}

Future<NotifyPrefs> loadNotifyPrefs() async {
  final r = await http.get(
    Uri.parse('$apiBase/api/notifications/prefs'),
    headers: Api.instance.authHeaders,
  ).timeout(const Duration(seconds: 15));
  if (r.statusCode != 200) return NotifyPrefs();
  return NotifyPrefs.fromJson(jsonDecode(r.body) as Map<String, dynamic>);
}

Future<NotifyPrefs> saveNotifyPrefs(NotifyPrefs p) async {
  final j = await Api.instance.putNotifyPrefs(p.toJson());
  return NotifyPrefs.fromJson(j);
}

Future<NotifyPrefs> patchNotifyPrefs(Map<String, dynamic> patch) async {
  final j = await Api.instance.putNotifyPrefs(patch);
  return NotifyPrefs.fromJson(j);
}

final _plugin = FlutterLocalNotificationsPlugin();

Future<void> _show(
  String title,
  String body,
  int id,
  String channel,
  String channelName,
  String channelDesc,
  String payload, {
  Int64List? vibrationPattern,
}) async {
  try {
    await _plugin.show(
      id: id,
      title: title,
      body: body.isEmpty ? null : body,
      notificationDetails: NotificationDetails(
        windows: const WindowsNotificationDetails(),
      ),
      payload: payload,
    );
  } catch (_) {}
}

String _notifTr(String ru, String en) => appLang.value == 'en' ? en : ru;

String _cleanSystemReplyText(String raw) => raw
    .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'</?[a-zA-Z0-9]+(?:\s[^>]*)?>'), '')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&amp;', '&')
    .trim();

int? _parseTicketIdFromRef(String? ref) {
  if (ref == null || ref.isEmpty) return null;
  final parts = ref.split(':');
  if (parts.length >= 2 && (parts[0] == 'ticket' || parts[0] == 't')) {
    final id = int.tryParse(parts[1]);
    return (id != null && id > 0) ? id : null;
  }
  return null;
}

bool _tryRouteFeedbackPayload(String payload) {
  if (payload != 'feedback' && !payload.startsWith('ticket:')) return false;
  final tid = _parseTicketIdFromRef(payload);
  final ctx = rootContext;
  if (ctx != null && ctx.mounted) {
    showFeedbackSheet(ctx, initialKind: 'my', initialTicketId: tid);
  } else {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final readyCtx = rootContext;
      if (readyCtx != null && readyCtx.mounted) {
        showFeedbackSheet(readyCtx, initialKind: 'my', initialTicketId: tid);
      }
    });
  }
  return true;
}

void Function(String payload)? _onOpen;
String? _pendingOpen;

/// [silent]: only move the «seen» mark (the pushes were already shown by the phone).
Future<void> checkNotifications({String? token, bool silent = false, bool foreground = false}) async {
  try {

    final apiTok = Api.instance.token;
    final hasInProcessSession = apiTok != null && apiTok.isNotEmpty;
    token ??= hasInProcessSession ? apiTok : null;
    if (token == null || token.isEmpty) {
      // Background WorkManager isolate has no in-memory Api session; read secure store there.
      try {
        token = await _store.read(key: 'poly_session_v1');
      } catch (_) {}
    }
    if (token == null || token.isEmpty) {
      unreadNotifications.value = 0;
      return;
    }

    final headers = {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };

    final lastIdKey = await _resolveScopedLastIdKey();
    final allowRustFallback = foreground || hasInProcessSession;
    final lastRaw = await _readNotifKv(lastIdKey, allowRustFallback: allowRustFallback);
    final after = lastRaw == null ? 0 : int.tryParse(lastRaw) ?? 0;
    final firstRun = lastRaw == null;

    final r = await http.get(
      Uri.parse('$apiBase/api/notifications?after=$after'),
      headers: headers,
    ).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) return;

    final data = jsonDecode(r.body) as Map<String, dynamic>;
    final latestId = (data['latest_id'] as num?)?.toInt() ?? 0;
    final unread = (data['unread_count'] as num?)?.toInt();
    if (unread != null) unreadNotifications.value = unread;
    final prefs = NotifyPrefs.fromJson((data['prefs'] as Map<String, dynamic>?) ?? {});

    if (firstRun) {
      await _writeNotifKv(lastIdKey, latestId.toString(), allowRustFallback: allowRustFallback);
      return;
    }

    final items = (data['items'] as List<dynamic>?) ?? [];
    var vibratedInvite = false;
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final id = (m['id'] as num).toInt();
      final kind = m['kind'] as String? ?? '';
      if (kind == 'listen_invite' && !prefs.lobbyInviteNotify) continue;
      if (foreground && !vibratedInvite && kind == 'listen_invite' && prefs.lobbyInviteNotify) {
        vibratedInvite = true;
        triggerLobbyInviteHaptic();
      }
      final actor = (m['actor'] as Map<String, dynamic>?) ?? {};
      final rawUser = actor['username'] as String?;
      final actorId = (actor['id'] as num?)?.toInt() ?? 0;
      final actorHandle = (rawUser != null && rawUser.isNotEmpty)
          ? rawUser
          : ((actor['handle'] as String?) ?? (actorId > 0 ? 'id:$actorId' : ''));
      final actorName = (actor['name'] as String?) ?? rawUser ?? '';
      final ref = m['ref'] as String?;
      final text = m['text'] as String? ?? '';
      // Already on the phone as a push notification (or just catching up the mark).
      if (silent || m['pushed'] == true) continue;

      String title, body, payload;
      var channel = 'poly_social';
      var channelName = 'Amigos e comentários';
      var channelDesc = 'Notificações sobre amigos e comentários';
      Int64List? vib;
      switch (kind) {
        case 'friend_request':
          title = '$actorName quer adicionar você como amigo';
          body = 'Abra o perfil para aceitar';
          payload = 'u:$actorHandle';
          break;
        case 'friend_accept':
          title = '$actorName agora está entre seus amigos';
          body = '';
          payload = 'u:$actorHandle';
          break;
        case 'comment':
          title = '$actorName deixou um comentário no seu perfil';
          body = text;
          payload = 'u:$actorHandle';
          break;
        case 'comment_like':
          title = '$actorName curtiu seu comentário';
          body = text;
          payload = 'u:$actorHandle';
          break;
        case 'listen_invite':
          title = '$actorName convida você para ouvir junto';
          body = 'Clique para entrar';
          payload = 'r:$ref';
          channel = 'poly_lobby_invite_v1';
          channelName = 'Convites para o lobby';
          channelDesc = 'Convites para ouvir música junto';
          vib = _lobbyInviteVibration;
          break;
        case 'playlist_like':
          title = '$actorName curtiu sua playlist';
          body = text;
          payload = 'p:$ref';
          break;
        case 'system_reply':
          final cleaned = _cleanSystemReplyText(text);
          final tid = _parseTicketIdFromRef(ref);
          title = tid != null
              ? _notifTr('Resposta da equipe Waveform · #$tid', 'Reply from Waveform · #$tid')
              : _notifTr('Resposta da equipe Waveform', 'Reply from Waveform');
          body = cleaned.isEmpty
              ? _notifTr('O status do seu chamado foi atualizado', 'Your ticket status was updated')
              : cleaned;
          payload = (ref != null && ref.startsWith('ticket:')) ? ref : 'feedback';
          channel = 'poly_support_v1';
          channelName = _notifTr('Chamados e suporte', 'Support & feedback');
          channelDesc = _notifTr(
            'Respostas e status de relatos de bug e ideias',
            'Replies and updates on bug reports and ideas',
          );
          break;
        default:
          continue;
      }

      await _show(title, body, id % 100000, channel, channelName, channelDesc, payload, vibrationPattern: vib);
      if (foreground) {
        final ctx = rootContext;
        if (ctx != null && ctx.mounted) {
          final msg = body.trim().isEmpty ? title : '$title: $body';
          ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
            SnackBar(
              content: Text(msg, maxLines: 2, overflow: TextOverflow.ellipsis),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 3),
            ),
          );
        }
      }
    }

    await _writeNotifKv(lastIdKey, latestId.toString(), allowRustFallback: allowRustFallback);

  } catch (_) {}
}

Timer? _pollTimer;

Future<void> initNotifications({required void Function(String payload) onOpen}) async {
  void dispatchOpen(String payload) {
    if (_tryRouteFeedbackPayload(payload)) return;
    onOpen(payload);
  }

  _onOpen = dispatchOpen;
  if (WidgetsBinding.instance.runtimeType.toString().contains('Test')) return;
  final pending = _pendingOpen;
  _pendingOpen = null;
  if (pending != null) Future.microtask(() => _onOpen?.call(pending));
  if (_notifInited) return;
  _notifInited = true;
  _lastNotifAccountId = Api.instance.account.value?.id;
  Api.instance.account.addListener(() {
    final nextId = Api.instance.account.value?.id;
    final prevId = _lastNotifAccountId;
    if (!Api.instance.signedIn) {
      unreadNotifications.value = 0;
      _lastNotifAccountId = null;
      unawaited(_clearNotifAccountState(prevId));
    } else {
      if (prevId != null && nextId != null && prevId != nextId) {
        _notifMemKv.clear();
      }
      _lastNotifAccountId = nextId;
      unawaited(checkNotifications(foreground: true));
    }
  });
  try {
      final initialized = await _plugin.initialize(
            settings: InitializationSettings(
              windows: const WindowsInitializationSettings(
                      appName: 'Waveform',
                      appUserModelId: 'Waveform',
                      guid: '7a4c2d81-5f3b-4c6e-9a12-8b3d4e5f6a7b',
                    ),
            ),
            onDidReceiveNotificationResponse: (NotificationResponse r) {
              if (r.payload != null) _onOpen?.call(r.payload!);
            },
          ) ??
          false;
      if (initialized) {
        final launchDetails = await _plugin.getNotificationAppLaunchDetails();
        if (launchDetails != null && launchDetails.didNotificationLaunchApp) {
          final payload = launchDetails.notificationResponse?.payload;
          if (payload != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _onOpen?.call(payload);
            });
          }
        }
      }
    } catch (_) {}

  _pollTimer?.cancel();
  _pollTimer = Timer.periodic(const Duration(seconds: 20), (_) {
    if (Api.instance.signedIn) checkNotifications(foreground: true);
  });
  if (Api.instance.signedIn) checkNotifications(foreground: true);

  WidgetsBinding.instance.addObserver(_lifecycle);
}

final _lifecycle = _AppLifecycleListener();

class _AppLifecycleListener extends WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (Api.instance.signedIn) checkNotifications(foreground: true);
    }
  }
}

