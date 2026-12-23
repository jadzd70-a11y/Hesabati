/// خادم Supabase وهمي (على 127.0.0.1) لعقد REST/GoTrue — مشترك بين الاختبارات.
///
/// ليس بديلاً عن اختبار مشروع حقيقي، لكنه يمرّ عبر مقابس وHTTP فعليين.
library;

import 'dart:convert';
import 'dart:io';

import 'totp.dart';

/// خادم HTTP حقيقي (على 127.0.0.1) يحاكي عقد Supabase REST/GoTrue.
/// الاختبار يمرّ عبر مقابس فعلية — لا كائنات وهمية.
class FakeSupabase {
  late HttpServer _server;
  final List<Map<String, Object?>> ops = <Map<String, Object?>>[];
  final Map<String, Map<String, Object?>> keyrings = <String, Map<String, Object?>>{};

  /// رموز روابط الاسترجاع (كما في رسالة Supabase: token=…&type=recovery).
  final Map<String, String> linkTokens = <String, String>{};

  /// يُصدر رمز رابط صالحاً لبريد ويعيده (لاختبار «لصق الرابط»).
  String addRecoveryLinkToken(String email) {
    final token = 'lk${linkTokens.length}${DateTime.now().microsecondsSinceEpoch}'
        'abcdef0123456789abcdef';
    linkTokens[token] = email.toLowerCase().trim();
    return token;
  }
  final List<Map<String, Object?>> devices = <Map<String, Object?>>[];
  final List<String> requestLog = <String>[];
  String userId = 'seed-user';

  /// صف `owner_identities` كما يراه الخادم (RLS: كل حساب يرى صفّه فقط).
  /// null ⇒ لا صف ⇒ الحساب ليس مالكاً.
  String? ownerIdentityUserId;

  /// يحاكي نسخة PostgREST لا تعرف الدالة بعد (كاش مخطط قديم): 404 PGRST202.
  /// يُستخدم لإثبات أن المسار الاحتياطي (جدول owner_identities) يكفي وحده.
  bool rpcIsOwnerMissing = false;

  /// عدد نداءات دالة `is_owner` (لإثبات أن التحقق جرى على الخادم فعلاً).
  int rpcIsOwnerCalls = 0;

  /// البُرد المسجّلة فعلياً — كي يُعيد التسجيل المكرر رداً صريحاً (422).
  final Map<String, String> usersByEmail = <String, String>{};

  /// كلمات المرور كما خزّنها الخادم — كي يُرفض الدخول بكلمة خاطئة (سلوك GoTrue).
  final Map<String, String> passwordsByEmail = <String, String>{};

  /// مسار يُغلق فيه المقبس **بعد** تنفيذ العملية وقبل إرسال أي رد.
  /// يحاكي «وصل الطلب، ونجح الخادم، وضاع الرد».
  String? dropAfterPath;

  /// يمنع أي رد على هذا المسار قبل تنفيذه — محاكاة انقطاع قبل الوصول.
  bool offline = false;

  /// عوامل TOTP لكل مستخدم (بريد → قائمة عوامل).
  final Map<String, List<Map<String, Object?>>> totpFactors =
      <String, List<Map<String, Object?>>>{};

  /// أسرار العوامل: factorId → secret (Base32).
  final Map<String, String> secrets = <String, String>{};

  /// آخر تحدي لكل عامل: factorId → challengeId.
  final Map<String, String> totpChallenges = <String, String>{};

  /// من رفع جلسته إلى AAL2 (بعد تحقق ناجح) — الإزالة تتطلبها.
  final Set<String> aal2Users = <String>{};

  /// عدد مرات رفض رمز TOTP (للتأكد من أن الرفض جرى فعلاً على الخادم).
  int totpRejections = 0;

  /// نداءات الخروج على الخادم (`POST /auth/v1/logout`) ونطاق كل نداء.
  int logoutCalls = 0;
  final List<String> logoutScopes = <String>[];

  /// آخر بريد فُتحت له جلسة — يستخدمه `PUT /auth/v1/user` ليعرف من يغيّر كلمته
  /// (الخادم الحقيقي يعرف ذلك من رمز الجلسة؛ هنا الرموز ثابتة للتبسيط).
  String? lastSessionEmail;

  /// يطلب تأكيد البريد (كما في مشروع حقيقي بمزوّد SMTP) — signUp بلا جلسة.
  bool requireEmailConfirmation = false;

  /// رموز البريد المرسلة: بريد → رمز (كي يحاكي الاختبار ما يصل للمستخدم).
  final Map<String, String> emailOtps = <String, String>{};

  /// البُرد المؤكَّدة (GoTrue: email_confirmed_at != null).
  /// عند `requireEmailConfirmation` يبقى الحساب غير مؤكد حتى التأكيد.
  final Set<String> confirmedEmails = <String>{};

  /// يحاكي ضغط المستخدم رابط التأكيد في بريده.
  void confirmEmail(String email) => confirmedEmails.add(email.trim().toLowerCase());

  /// آخر مسار طلب رمز: هل استُخدم magic-link (/otp) أم استرجاع الكود (/recover)؟
  bool get usedMagicLinkEndpoint =>
      requestLog.any((line) => line.contains('/auth/v1/otp'));
  bool get usedRecoveryEndpoint =>
      requestLog.any((line) => line.contains('/auth/v1/recover'));

  /// ميتاداتا المستخدم كما خزّنها signUp (الاسم الكامل…).
  final Map<String, Map<String, Object?>> userMetadata =
      <String, Map<String, Object?>>{};

  /// صارم: لا يقبل تسجيل دخول لبريد غير مسجّل (السلوك الحقيقي).
  /// الافتراضي متسامح كي لا تتغيّر الاختبارات القديمة.
  bool strictUsers = false;

  String get url => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> stop() async => _server.close(force: true);

  /// معرّفات المستخدمين التي رُفعت لها مفاتيح (للتحقق من عدم التكرار).
  List<String> userIdsInKeyrings() => keyrings.keys.toList()..sort();

  Future<String> _readBody(HttpRequest request) =>
      utf8.decoder.bind(request).join();

  Future<void> _json(HttpRequest request, Object? body, {int status = 200}) async {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    if (body != null) {
      request.response.write(jsonEncode(body));
    }
    await request.response.close();
  }

  Future<void> _drop(HttpRequest request) async {
    final socket = await request.response.detachSocket(writeHeaders: false);
    socket.destroy();
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    final body = await _readBody(request);
    requestLog.add('${request.method} $path');

    if (offline) {
      await _drop(request);
      return;
    }

    if (path == '/auth/v1/signup') {
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;
      final email = ((data['email'] as String?) ?? 'user@example.com').toLowerCase();

      if (path == dropAfterPath) {
        // الخادم ينشئ الحساب فعلاً ثم يضيع الرد.
        usersByEmail.putIfAbsent(email, () => 'user-${usersByEmail.length + 1}');
        passwordsByEmail[email] = (data['password'] as String?) ?? '';
        await _drop(request);
        return;
      }

      final existing = usersByEmail[email];
      if (existing != null) {
        await _json(
          request,
          <String, Object?>{
            'code': 422,
            'error_code': 'user_already_exists',
            'msg': 'User already registered',
          },
          status: 422,
        );
        return;
      }
      final meta = (data['data'] as Map?)?.cast<String, Object?>();
      if (meta != null) userMetadata[email] = meta;
      usersByEmail[email] = userId;
      passwordsByEmail[email] = (data['password'] as String?) ?? '';
      lastSessionEmail = email;
      if (!requireEmailConfirmation) confirmedEmails.add(email);
      if (requireEmailConfirmation) {
        await _json(request, <String, Object?>{
          'id': userId,
          'email': email,
          'confirmation_sent_at': DateTime.now().toUtc().toIso8601String(),
        });
        return;
      }
      lastSessionEmail = email;
      await _json(request, <String, Object?>{
        'access_token': 'token-abc',
        'refresh_token': 'refresh-abc',
        'user': <String, Object?>{'id': userId, 'email': email},
      });
      return;
    }

    if (path == '/auth/v1/logout' && request.method == 'POST') {
      final scope = request.uri.queryParameters['scope'] ?? 'local';
      logoutCalls++;
      logoutScopes.add(scope);
      await _json(request, null, status: 204);
      return;
    }

    if (path == '/auth/v1/token') {
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;

      // تجديد الرمز: لا بريد في الطلب — نُعيد آخر جلسة معروفة (مثل GoTrue).
      if (data['refresh_token'] != null) {
        final owner = lastSessionEmail ??
            (usersByEmail.isEmpty ? null : usersByEmail.keys.first);
        if (owner == null) {
          await _json(request, <String, Object?>{'error': 'invalid_grant'}, status: 400);
          return;
        }
        lastSessionEmail = owner;
        await _json(request, <String, Object?>{
          'access_token': 'token-abc',
          'refresh_token': 'refresh-abc',
          'user': <String, Object?>{
            'id': usersByEmail[owner] ?? userId,
            'email': owner,
          },
        });
        return;
      }

      final email = ((data['email'] as String?) ?? 'user@example.com').toLowerCase();
      final known = usersByEmail[email];
      final stored = passwordsByEmail[email];
      if (strictUsers &&
          stored != null &&
          stored != ((data['password'] as String?) ?? '')) {
        await _json(
          request,
          <String, Object?>{
            'error': 'invalid_grant',
            'error_description': 'Invalid login credentials',
          },
          status: 400,
        );
        return;
      }
      if (known == null && strictUsers) {
        await _json(
          request,
          <String, Object?>{
            'error': 'invalid_grant',
            'error_description': 'Invalid login credentials',
          },
          status: 400,
        );
        return;
      }
      if (requireEmailConfirmation && !confirmedEmails.contains(email)) {
        await _json(
          request,
          <String, Object?>{
            'code': 400,
            'error_code': 'email_not_confirmed',
            'msg': 'Email not confirmed',
          },
          status: 400,
        );
        return;
      }
      lastSessionEmail = email;
      await _json(request, <String, Object?>{
        'access_token': 'token-abc',
        'refresh_token': 'refresh-abc',
        'user': <String, Object?>{'id': known ?? userId, 'email': email},
      });
      return;
    }

    // ---------- رمز البريد (OTP) ----------
    if (path == '/auth/v1/resend' && request.method == 'POST') {
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;
      final email = '${data['email'] ?? ''}'.toLowerCase();
      if (!usersByEmail.containsKey(email)) {
        await _json(request, <String, Object?>{'message': 'user not found'}, status: 422);
        return;
      }
      emailOtps[email] = '246810';
      await _json(request, <String, Object?>{});
      return;
    }

    if (path == '/auth/v1/recover' && request.method == 'POST') {
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;
      final email = '${data['email'] ?? ''}'.toLowerCase();
      if (!usersByEmail.containsKey(email)) {
        // GoTrue الحقيقي يرد 200 غالباً؛ هنا نرد 422 لاختبار معالجة الخطأ أيضاً.
        await _json(request, <String, Object?>{'message': 'user not found'}, status: 422);
        return;
      }
      emailOtps[email] = '246810';
      await _json(request, <String, Object?>{});
      return;
    }

    if (path == '/auth/v1/verify' && request.method == 'POST') {
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;
      final email = '${data['email'] ?? ''}'.toLowerCase();
      final token = '${data['token'] ?? data['token_hash'] ?? ''}';
      final type = '${data['type'] ?? 'email'}';
      if (type != 'recovery' && type != 'email' && type != 'signup') {
        await _json(request, <String, Object?>{'message': 'invalid type'}, status: 400);
        return;
      }
      // رمز رابط البريد: طويل، ويُربط بالبريد عبر جدول الروابط.
      String? linkEmail;
      if (type == 'recovery' && linkTokens.containsKey(token)) {
        linkEmail = linkTokens.remove(token);
      }
      final resolvedEmail = email.isNotEmpty ? email : (linkEmail ?? '');
      final expected = emailOtps[resolvedEmail];
      final matchesOtp = expected != null && token == expected;
      if (!matchesOtp && linkEmail == null) {
        await _json(request, <String, Object?>{'message': 'invalid token'}, status: 403);
        return;
      }
      if (matchesOtp) emailOtps.remove(resolvedEmail);
      lastSessionEmail = resolvedEmail;
      await _json(request, <String, Object?>{
        'access_token': 'token-otp-$resolvedEmail',
        'refresh_token': 'refresh-otp-$resolvedEmail',
        'user': <String, Object?>{
          'id': usersByEmail[resolvedEmail],
          'email': resolvedEmail,
        },
      });
      return;
    }

    // ---------- TOTP (GoTrue MFA) ----------
    if (path == '/auth/v1/user' && request.method == 'GET') {
      final email = lastSessionEmail;
      if (email == null) {
        await _json(request, <String, Object?>{'message': 'unauthorized'}, status: 401);
        return;
      }
      await _json(request, <String, Object?>{
        'id': usersByEmail[email],
        'email': email,
        'factors': totpFactors[email] ?? const <Map<String, Object?>>[],
      });
      return;
    }

    if (path == '/auth/v1/factors' && request.method == 'POST') {
      final email = lastSessionEmail;
      if (email == null) {
        await _json(request, <String, Object?>{'message': 'unauthorized'}, status: 401);
        return;
      }
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;
      final friendly = '${data['friendly_name'] ?? 'Hesabati'}';
      final factorId = 'factor-${(totpFactors[email]?.length ?? 0) + 1}';
      final secret = randomBase32(32);
      final factor = <String, Object?>{
        'id': factorId,
        'factor_type': 'totp',
        'status': 'unverified',
        'friendly_name': friendly,
      };
      totpFactors.putIfAbsent(email, () => <Map<String, Object?>>[]).add(factor);
      secrets[factorId] = secret;
      await _json(request, <String, Object?>{
        'id': factorId,
        'type': 'totp',
        'totp': <String, Object?>{
          'secret': secret,
          'uri': 'otpauth://totp/Hesabati:$email?secret=$secret&issuer=Hesabati',
          'qr_code': '',
        },
      });
      return;
    }

    final challengeMatch =
        RegExp(r'^/auth/v1/factors/([^/]+)/challenge$').firstMatch(path);
    if (challengeMatch != null && request.method == 'POST') {
      final factorId = challengeMatch.group(1)!;
      final challengeId = 'challenge-$factorId-${totpChallenges.length + 1}';
      totpChallenges[factorId] = challengeId;
      await _json(request, <String, Object?>{'id': challengeId});
      return;
    }

    final verifyMatch =
        RegExp(r'^/auth/v1/factors/([^/]+)/verify$').firstMatch(path);
    if (verifyMatch != null && request.method == 'POST') {
      final factorId = verifyMatch.group(1)!;
      final email = lastSessionEmail;
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;
      final code = '${data['code'] ?? ''}';
      final challengeId = '${data['challenge_id'] ?? ''}';
      final secret = secrets[factorId];
      final challengeOk = totpChallenges[factorId] == challengeId;
      if (email == null || secret == null || !challengeOk || !totpIsValid(secret, code)) {
        totpRejections++;
        await _json(request, <String, Object?>{'message': 'Invalid TOTP code entered'}, status: 422);
        return;
      }
      for (final factor in totpFactors[email] ?? <Map<String, Object?>>[]) {
        if (factor['id'] == factorId) factor['status'] = 'verified';
      }
      aal2Users.add(email);
      await _json(request, <String, Object?>{
        'access_token': 'token-aal2-$email',
        'refresh_token': 'refresh-aal2-$email',
        'user': <String, Object?>{
          'id': usersByEmail[email],
          'email': email,
          'factors': totpFactors[email] ?? const <Map<String, Object?>>[],
        },
      });
      return;
    }

    final unenrollMatch =
        RegExp(r'^/auth/v1/factors/([^/]+)$').firstMatch(path);
    if (unenrollMatch != null && request.method == 'DELETE') {
      final factorId = unenrollMatch.group(1)!;
      final email = lastSessionEmail;
      final bearer = request.headers.value('Authorization') ?? '';
      if (email == null || !bearer.startsWith('Bearer ')) {
        await _json(request, <String, Object?>{'message': 'unauthorized'}, status: 401);
        return;
      }
      if (!aal2Users.contains(email)) {
        await _json(request, <String, Object?>{'message': 'AAL2 required'}, status: 403);
        return;
      }
      totpFactors[email]?.removeWhere((f) => f['id'] == factorId);
      secrets.remove(factorId);
      await _json(request, null, status: 200);
      return;
    }

    // تغيير كلمة المرور — يتطلب رمز جلسة، ويُحدّث «كلمة المرور على الخادم» فقط.
    if (path == '/auth/v1/user' && request.method == 'PUT') {
      final bearer = request.headers.value('Authorization') ?? '';
      final target = lastSessionEmail;
      if (!bearer.startsWith('Bearer ') || target == null) {
        await _json(request, <String, Object?>{'message': 'unauthorized'}, status: 401);
        return;
      }
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;
      final next = (data['password'] as String?) ?? '';
      if (next.length < 8) {
        await _json(request, <String, Object?>{'message': 'weak_password'}, status: 422);
        return;
      }
      passwordsByEmail[target] = next;
      await _json(request, <String, Object?>{'user': <String, Object?>{'email': target}});
      return;
    }

    if (request.headers.value('apikey') == null) {
      await _json(request, <String, Object?>{'message': 'missing apikey'}, status: 401);
      return;
    }
    if (!(request.headers.value('authorization') ?? '').startsWith('Bearer ')) {
      await _json(request, <String, Object?>{'message': 'missing bearer'}, status: 401);
      return;
    }

    if (path == '/rest/v1/rpc/is_owner' && request.method == 'POST') {
      rpcIsOwnerCalls += 1;
      if (rpcIsOwnerMissing) {
        await _json(
          request,
          <String, Object?>{
            'code': 'PGRST202',
            'message': 'Could not find the function public.is_owner',
          },
          status: 404,
        );
        return;
      }
      await _json(request, ownerIdentityUserId != null && ownerIdentityUserId == userId);
      return;
    }
    if (path == '/rest/v1/owner_identities' && request.method == 'GET') {
      // RLS: لا يرى الحساب إلا صفّه هو.
      final rows = ownerIdentityUserId == null
          ? const <Map<String, Object?>>[]
          : <Map<String, Object?>>[
              <String, Object?>{'user_id': ownerIdentityUserId},
            ];
      await _json(request, rows);
      return;
    }
    if (path == '/rest/v1/keyrings' && request.method == 'POST') {
      final data = (jsonDecode(body) as Map).cast<String, Object?>();
      keyrings[data['user_id'] as String] = data;
      if (path == dropAfterPath) {
        await _drop(request);
        return;
      }
      await _json(request, null, status: 201);
      return;
    }
    if (path == '/rest/v1/keyrings' && request.method == 'GET') {
      final wanted = request.uri.queryParameters['user_id']?.replaceFirst('eq.', '');
      final row = keyrings[wanted];
      await _json(request, row == null ? <Object?>[] : <Object?>[row]);
      return;
    }
    if (path == '/rest/v1/devices' && request.method == 'POST') {
      final data = (jsonDecode(body) as Map).cast<String, Object?>();
      devices.removeWhere((d) =>
          d['user_id'] == data['user_id'] && d['device_id'] == data['device_id']);
      devices.add(data);
      await _json(request, null, status: 201);
      return;
    }
    if (path == '/rest/v1/devices' && request.method == 'PATCH') {
      final id = request.uri.queryParameters['device_id']?.replaceFirst('eq.', '');
      for (final d in devices) {
        if (d['device_id'] == id) d['revoked'] = true;
      }
      await _json(request, null, status: 200);
      return;
    }
    if (path == '/rest/v1/devices' && request.method == 'GET') {
      await _json(request, devices);
      return;
    }
    if (path == '/rest/v1/ops' && request.method == 'POST') {
      final rows = jsonDecode(body) as List;
      for (final row in rows) {
        final map = (row as Map).cast<String, Object?>();
        if (!ops.any((o) => o['op_id'] == map['op_id'])) ops.add(map);
      }
      await _json(request, null, status: 201);
      return;
    }
    if (path == '/rest/v1/ops' && request.method == 'GET') {
      final since = request.uri.queryParameters['hlc']?.replaceFirst('gt.', '');
      final wanted = request.uri.queryParameters['user_id']?.replaceFirst('eq.', '');
      final rows = ops
          .where((o) => wanted == null || o['user_id'] == wanted)
          .where((o) => since == null || (o['hlc'] as String).compareTo(since) > 0)
          .toList();
      await _json(request, rows);
      return;
    }

    await _json(request, <String, Object?>{'message': 'not found'}, status: 404);
  }
}
