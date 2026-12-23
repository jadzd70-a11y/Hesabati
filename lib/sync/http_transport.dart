/// نقل HTTP حقيقي إلى Supabase (GoTrue للمصادقة + PostgREST للبيانات).
///
/// لا يستخدم حزمة `http` (غير موجودة في القفل) بل `dart:io`، ويعتمد على عقد
/// REST القياسي فقط — بلا دوال خادم مخصّصة، كي يعمل على مشروع Supabase عادي
/// بعد تطبيق ملف SQL المرفق في `supabase/migrations/`.
///
/// ما يراه الخادم: بريد، تجزئة كلمة مرور (تديرها GoTrue)، معرّفات أجهزة،
/// وترويسات عمليات **مشفّرة**. لا يرى أي مبلغ أو اسم جدول مالي.
library;

import 'dart:convert';
import 'dart:io';

import 'sync_engine.dart';

/// إعدادات المشروع — تُمرَّر عبر `--dart-define` ولا تُخزَّن في المستودع.
class SupabaseConfig {
  final String url;
  final String anonKey;

  const SupabaseConfig({required this.url, required this.anonKey});

  bool get isConfigured => url.trim().isNotEmpty && anonKey.trim().isNotEmpty;

  static const SupabaseConfig fromEnvironment = SupabaseConfig(
    url: String.fromEnvironment('SUPABASE_URL', defaultValue: ''),
    anonKey: String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: ''),
  );
}

class HttpTransportException implements Exception {
  final int statusCode;

  /// جسم الرد كما وصل (يُستخدم في التشخيص ولا يُعرض للمستخدم كاملاً).
  final String message;

  /// رمز الخطأ من GoTrue/PostgREST (مثل invalid_credentials، email_not_confirmed).
  final String? errorCode;

  /// نص الخطأ البشري من الخادم (msg / message / error_description).
  final String? errorText;

  const HttpTransportException(
    this.statusCode,
    this.message, {
    this.errorCode,
    this.errorText,
  });

  @override
  String toString() =>
      'HTTP $statusCode${errorCode == null ? '' : ' [$errorCode]'}: '
      '${errorText ?? message}';

  /// فشل شبكة/اتصال ⇒ يُعامل كـ"بلا إنترنت" ويُعاد المحاولة.
  bool get isOffline => statusCode == 0 || statusCode >= 500;

  /// سطر تشخيص قصير للمستخدم: رمز الخطأ الحقيقي لا رسالة عامة.
  String get diagnostic {
    final code = errorCode;
    final text = errorText;
    if (code == null && text == null) return '';
    return '${code == null ? '' : '[$code] '}${text ?? ''}'.trim();
  }
}

class SupabaseSession {
  final String accessToken;
  final String refreshToken;
  final String userId;
  final String email;

  const SupabaseSession({
    required this.accessToken,
    required this.refreshToken,
    required this.userId,
    required this.email,
  });
}

class SupabaseRestClient {
  SupabaseRestClient({
    required this.config,
    HttpClient? httpClient,
    this.timeout = const Duration(seconds: 20),
  }) : _http = httpClient ?? HttpClient();

  final SupabaseConfig config;
  final Duration timeout;
  final HttpClient _http;

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('${config.url.replaceAll(RegExp(r'/+$'), '')}$path')
          .replace(queryParameters: query);

  Map<String, String> get _baseHeaders => <String, String>{
        'apikey': config.anonKey,
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      };

  Future<Map<String, Object?>> _send(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
  }) async {
    HttpClientRequest request;
    try {
      request = await _http.openUrl(method, uri).timeout(timeout);
    } on SocketException catch (e) {
      throw HttpTransportException(0, 'لا يوجد اتصال بالشبكة: ${e.message}');
    } catch (e) {
      throw HttpTransportException(0, 'تعذر الاتصال: $e');
    }

    headers?.forEach(request.headers.set);
    if (body != null) {
      request.add(utf8.encode(jsonEncode(body)));
    }

    HttpClientResponse response;
    try {
      response = await request.close().timeout(timeout);
    } on SocketException catch (e) {
      throw HttpTransportException(0, 'انقطع الاتصال: ${e.message}');
    }

    final text = await utf8.decoder.bind(response).join();
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      throw _errorFrom(status, text);
    }
    if (text.trim().isEmpty) return <String, Object?>{};
    final decoded = jsonDecode(text);
    if (decoded is Map) return decoded.cast<String, Object?>();
    if (decoded is List) return <String, Object?>{'items': decoded};
    return <String, Object?>{'value': decoded};
  }

  /// يستخرج رمز الخطأ ورسالته من رد GoTrue/PostgREST بدل إخفاء السبب.
  static HttpTransportException _errorFrom(int status, String body) {
    String? code;
    String? text;
    if (body.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map) {
          final map = decoded.cast<String, Object?>();
          final rawCode = map['error_code'] ?? map['error'] ?? map['code'];
          if (rawCode != null) code = rawCode.toString();
          final rawText = map['msg'] ?? map['message'] ?? map['error_description'];
          if (rawText != null) text = rawText.toString();
        }
      } catch (_) {
        // رد غير JSON (بوابة/شبكة) — نحتفظ بالنص كما هو.
      }
    }
    return HttpTransportException(
      status,
      body.isEmpty ? 'فشل الطلب' : body,
      errorCode: code,
      errorText: text,
    );
  }

  // ---------- المصادقة (GoTrue) ----------

  Future<SupabaseSession> signUp({
    required String email,
    required String password,
    String? fullName,
    String? emailRedirectTo,
  }) async {
    final result = await _send(
      'POST',
      _uri('/auth/v1/signup'),
      headers: _baseHeaders,
      body: <String, Object?>{
        'email': email,
        'password': password,
        if (fullName != null && fullName.trim().isNotEmpty)
          'data': <String, Object?>{'full_name': fullName.trim()},
        if (emailRedirectTo != null && emailRedirectTo.isNotEmpty)
          'options': <String, Object?>{'email_redirect_to': emailRedirectTo},
      },
    );
    // مشروع يطلب تأكيد البريد: يُعيد GoTrue هوية المستخدم بلا رمز وصول.
    // نعيد جلسة بلا رمز (لا استثناء) كي يتعامل المستدعي مع حالة «بانتظار التأكيد».
    final token = result['access_token'] as String?;
    if (token == null || token.isEmpty) {
      final user = (result['user'] as Map?)?.cast<String, Object?>();
      final pendingId = user?['id'] as String? ?? result['id'] as String?;
      if (pendingId != null) {
        return SupabaseSession(
          accessToken: '',
          refreshToken: '',
          userId: pendingId,
          email: (user?['email'] as String?) ?? email,
        );
      }
    }
    return _sessionFrom(result, email);
  }

  /// يرسل رسالة **استرجاع الكود السري** (قالب Reset password).
  ///
  /// لا يستخدم `/auth/v1/otp` إطلاقاً: ذلك المسار يرسل Magic Link
  /// («Your sign-in link») ويسمح بدخول بلا كود سري — وهو ما نرفضه.
  Future<void> sendPasswordRecovery({
    required String email,
    String? redirectTo,
  }) async {
    await _send(
      'POST',
      _uri('/auth/v1/recover', <String, String>{
        if (redirectTo != null && redirectTo.isNotEmpty)
          'redirect_to': redirectTo,
      }),
      headers: _baseHeaders,
      body: <String, Object?>{'email': email},
    );
  }

  /// يعيد إرسال رابط تأكيد البريد (يُستخدم فقط إن كان المشروع يطلب التأكيد).
  Future<void> resendConfirmation({required String email}) async {
    await _send(
      'POST',
      _uri('/auth/v1/resend'),
      headers: _baseHeaders,
      body: <String, Object?>{'type': 'signup', 'email': email},
    );
  }

  /// يتحقق برابط/رمز مُهشَّر (يستخدمه الاختبار الحقيقي فقط).
  Future<SupabaseSession> verifyTokenHash({
    required String tokenHash,
    String type = 'email',
    String email = '',
  }) async {
    final result = await _send(
      'POST',
      _uri('/auth/v1/verify'),
      headers: _baseHeaders,
      body: <String, Object?>{
        'type': type,
        'token_hash': tokenHash,
        if (email.isNotEmpty) 'email': email,
      },
    );
    return _sessionFrom(result, email);
  }

  Future<SupabaseSession> signIn({
    required String email,
    required String password,
  }) async {
    final result = await _send(
      'POST',
      _uri('/auth/v1/token', <String, String>{'grant_type': 'password'}),
      headers: _baseHeaders,
      body: <String, Object?>{'email': email, 'password': password},
    );
    return _sessionFrom(result, email);
  }

  /// إلغاء الجلسة على الخادم (GoTrue `POST /auth/v1/logout`).
  ///
  /// [scope]:
  /// - `local` (افتراضي): هذه الجلسة وحدها — يُستدعى عند الخروج العادي.
  /// - `others`: كل الجلسات الأخرى ويبقى الحالي — تنظيف بلا تسجيل خروج.
  /// - `global`: كل جلسات المستخدم.
  Future<void> logout({
    required SupabaseSession session,
    String scope = 'local',
  }) async {
    await _send(
      'POST',
      _uri('/auth/v1/logout', <String, String>{'scope': scope}),
      headers: _auth(session),
    );
  }

  Future<SupabaseSession> refresh(SupabaseSession previous) async {
    final result = await _send(
      'POST',
      _uri('/auth/v1/token', <String, String>{'grant_type': 'refresh_token'}),
      headers: _baseHeaders,
      body: <String, Object?>{'refresh_token': previous.refreshToken},
    );
    return _sessionFrom(result, previous.email);
  }

  // ---------- التحقق الثنائي TOTP (GoTrue MFA) ----------

  /// بيانات المستخدم كما يراها الخادم — تحتوي قائمة عوامل MFA.
  Future<Map<String, Object?>> fetchUser({required SupabaseSession session}) async {
    return _send('GET', _uri('/auth/v1/user'), headers: _auth(session));
  }

  /// يبدأ تسجيل عامل TOTP: يعيد `{id, totp:{qr_code, secret, uri}}`.
  Future<Map<String, Object?>> enrollTotp({
    required SupabaseSession session,
    required String friendlyName,
  }) async {
    return _send(
      'POST',
      _uri('/auth/v1/factors'),
      headers: _auth(session),
      body: <String, Object?>{
        'factor_type': 'totp',
        'friendly_name': friendlyName,
      },
    );
  }

  /// تحدّي جديد لعامل TOTP — يعيد معرّف التحدي.
  Future<String> challengeTotp({
    required SupabaseSession session,
    required String factorId,
  }) async {
    final result = await _send(
      'POST',
      _uri('/auth/v1/factors/$factorId/challenge'),
      headers: _auth(session),
      body: const <String, Object?>{},
    );
    final id = result['id'];
    if (id is! String || id.isEmpty) {
      throw const HttpTransportException(0, 'لم يُرجِع الخادم تحدّي تحقق صالحاً');
    }
    return id;
  }

  /// يتحقق من رمز TOTP ويعيد جلسة مرفوعة (AAL2) برموز جديدة.
  Future<SupabaseSession> verifyTotp({
    required SupabaseSession session,
    required String factorId,
    required String code,
  }) async {
    final challengeId =
        await challengeTotp(session: session, factorId: factorId);
    final result = await _send(
      'POST',
      _uri('/auth/v1/factors/$factorId/verify'),
      headers: _auth(session),
      body: <String, Object?>{
        'challenge_id': challengeId,
        'code': code,
      },
    );
    return _sessionFrom(result, session.email);
  }

  /// إزالة عامل (يتطلب جلسة AAL2 بعد التحقق).
  Future<void> unenrollFactor({
    required SupabaseSession session,
    required String factorId,
  }) async {
    await _send(
      'DELETE',
      _uri('/auth/v1/factors/$factorId'),
      headers: _auth(session),
    );
  }

  /// تغيير كلمة المرور على الخادم (GoTrue). يتطلب رمز الجلسة الحالي.
  ///
  /// لا يُرسل أي مفتاح تشفير: الخادم يعرف كلمة المرور فقط، والمفتاح الرئيسي
  /// يبقى على الجهاز.
  Future<void> updatePassword({
    required SupabaseSession session,
    required String password,
  }) async {
    await _send(
      'PUT',
      _uri('/auth/v1/user'),
      headers: _auth(session),
      body: <String, Object?>{'password': password},
    );
  }

  /// دخول عبر مزوّد خارجي (Google) بـid_token — **بلا إنشاء حساب**.
  ///
  /// يستخدمه الربط والدخول معاً: إن كانت الهوية مربوطة سلفاً يعيد نفس `user_id`،
  /// وإن لم تكن مربوطة يرفض الخادم بدل إنشاء حساب جديد (shouldCreateUser=false).
  Future<SupabaseSession> signInWithIdToken({
    required String provider,
    required String idToken,
    bool shouldCreateUser = false,
  }) async {
    final result = await _send(
      'POST',
      _uri('/auth/v1/token', <String, String>{'grant_type': 'id_token'}),
      headers: _baseHeaders,
      body: <String, Object?>{
        'provider': provider,
        'id_token': idToken,
        'should_create_user': shouldCreateUser,
      },
    );
    return _sessionFrom(result, '');
  }

  /// تبديل كود PKCE بجلسة (يستخدمه ربط Google).
  Future<SupabaseSession> exchangePkceCode({
    required String authCode,
    required String codeVerifier,
  }) async {
    final result = await _send(
      'POST',
      _uri('/auth/v1/token', <String, String>{'grant_type': 'pkce'}),
      headers: _baseHeaders,
      body: <String, Object?>{
        'auth_code': authCode,
        'code_verifier': codeVerifier,
      },
    );
    return _sessionFrom(result, '');
  }

  SupabaseSession _sessionFrom(Map<String, Object?> json, String email) {
    final token = json['access_token'] as String?;
    final user = (json['user'] as Map?)?.cast<String, Object?>();
    final userId = user?['id'] as String? ?? json['id'] as String?;
    if (token == null || token.isEmpty || userId == null) {
      // حساب جديد بانتظار تأكيد البريد — لا جلسة بعد.
      throw const HttpTransportException(
        401,
        'تعذر بدء الجلسة. إن كان الحساب جديداً فأكّد البريد الإلكتروني ثم سجّل الدخول.',
      );
    }
    return SupabaseSession(
      accessToken: token,
      refreshToken: json['refresh_token'] as String? ?? '',
      userId: userId,
      email: (user?['email'] as String?) ?? email,
    );
  }

  Map<String, String> _auth(SupabaseSession session) => <String, String>{
        ..._baseHeaders,
        // بلا توكن = طلب مجهول حقيقي (دور anon). إرسال مفتاح النشر كـBearer
        // يجعل PostgREST يرفض الطلب بـ400 لأنه ليس JWT.
        if (session.accessToken.isNotEmpty)
          'Authorization': 'Bearer ${session.accessToken}',
      };

  // ---------- حزمة المفاتيح والأجهزة ----------

  Future<void> upsertKeyring({
    required SupabaseSession session,
    required Map<String, Object?> keyring,
  }) async {
    await _send(
      'POST',
      _uri('/rest/v1/keyrings', <String, String>{'on_conflict': 'user_id'}),
      headers: <String, String>{
        ..._auth(session),
        'Prefer': 'resolution=merge-duplicates,return=minimal',
      },
      body: <String, Object?>{...keyring, 'user_id': session.userId},
    );
  }

  Future<Map<String, Object?>?> fetchKeyring(SupabaseSession session) async {
    final result = await _send(
      'GET',
      _uri('/rest/v1/keyrings', <String, String>{
        'select': '*',
        'user_id': 'eq.${session.userId}',
        'limit': '1',
      }),
      headers: _auth(session),
    );
    final items = (result['items'] as List?) ?? const <Object?>[];
    if (items.isEmpty) return null;
    return (items.first as Map).cast<String, Object?>();
  }

  Future<void> registerDevice({
    required SupabaseSession session,
    required String deviceId,
    required String deviceName,
    required String wrappedMasterKey,
  }) async {
    await _send(
      'POST',
      _uri('/rest/v1/devices', <String, String>{'on_conflict': 'user_id,device_id'}),
      headers: <String, String>{
        ..._auth(session),
        'Prefer': 'resolution=merge-duplicates,return=minimal',
      },
      body: <String, Object?>{
        'user_id': session.userId,
        'device_id': deviceId,
        'device_name': deviceName,
        'wrapped_master_key': wrappedMasterKey,
        'revoked': false,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
    );
  }

  Future<void> revokeDevice({
    required SupabaseSession session,
    required String deviceId,
  }) async {
    await _send(
      'PATCH',
      _uri('/rest/v1/devices', <String, String>{
        'user_id': 'eq.${session.userId}',
        'device_id': 'eq.$deviceId',
      }),
      headers: <String, String>{
        ..._auth(session),
        'Prefer': 'return=minimal',
      },
      body: <String, Object?>{
        'revoked': true,
        'revoked_at': DateTime.now().toUtc().toIso8601String(),
      },
    );
  }

  Future<List<Map<String, Object?>>> listDevices(SupabaseSession session) async {
    final result = await _send(
      'GET',
      _uri('/rest/v1/devices', <String, String>{
        'select': '*',
        'user_id': 'eq.${session.userId}',
        'order': 'updated_at.desc',
      }),
      headers: _auth(session),
    );
    final items = (result['items'] as List?) ?? const <Object?>[];
    return items.map((e) => (e as Map).cast<String, Object?>()).toList(growable: false);
  }

  /// يفتح جهازاً جديداً بحزمة المفاتيح المغلّفة له.
  Future<String?> fetchDeviceKeyBlob({
    required SupabaseSession session,
    required String deviceId,
  }) async {
    final result = await _send(
      'GET',
      _uri('/rest/v1/devices', <String, String>{
        'select': 'wrapped_master_key,revoked',
        'user_id': 'eq.${session.userId}',
        'device_id': 'eq.$deviceId',
        'limit': '1',
      }),
      headers: _auth(session),
    );
    final items = (result['items'] as List?) ?? const <Object?>[];
    if (items.isEmpty) return null;
    final row = (items.first as Map).cast<String, Object?>();
    if (row['revoked'] == true) return null;
    return row['wrapped_master_key'] as String?;
  }

  // ---------- العمليات المشفّرة ----------

  Future<void> pushOps({
    required SupabaseSession session,
    required List<Map<String, Object?>> rows,
  }) async {
    if (rows.isEmpty) return;
    Future<void> send(List<Map<String, Object?>> payload) => _send(
          'POST',
          _uri('/rest/v1/ops', <String, String>{'on_conflict': 'op_id'}),
          headers: <String, String>{
            ..._auth(session),
            'Prefer': 'resolution=ignore-duplicates,return=minimal',
          },
          body: payload
              .map((r) => <String, Object?>{...r, 'user_id': session.userId})
              .toList(growable: false),
        );

    try {
      await send(rows);
    } on HttpTransportException catch (e) {
      // مشروع لم يُطبَّق عليه ترحيل صفحات المالك بعد (لا يزال بلا عمود domain):
      // نُعيد المحاولة بلا العمود بدل أن يتعطّل كل الرفع. الحماية تبقى على
      // الخادم عندما يكون الترحيل مطبَّقاً (حرس owner domain).
      final text = '${e.errorText ?? ''} ${e.errorCode ?? ''} ${e.toString()}'.toLowerCase();
      final missingDomainColumn = e.statusCode == 400 &&
          rows.any((r) => r.containsKey('domain')) &&
          (text.contains('domain') || text.contains('pgrst204') || text.contains('column'));
      if (!missingDomainColumn) rethrow;
      await send(
        rows
            .map((r) => Map<String, Object?>.from(r)..remove('domain'))
            .toList(growable: false),
      );
    }
  }

  /// هل هذا الحساب هو مالك التطبيق؟ القرار على الخادم فقط (دالة SECURITY DEFINER).
  /// أي فشل (شبكة/دالة غير موجودة) ⇒ يُرمى استثناء ويعالجه المستدعي.
  Future<bool> rpcIsOwner({required String accessToken}) async {
    final result = await _send(
      'POST',
      _uri('/rest/v1/rpc/is_owner'),
      headers: <String, String>{
        ..._baseHeaders,
        if (accessToken.isNotEmpty) 'Authorization': 'Bearer $accessToken',
      },
      body: const <String, Object?>{},
    );
    final value = result['value'] ?? result['items'];
    return value == true || value == 'true';
  }

  /// مسار احتياطي للتحقق من المالك: قراءة صفوف `owner_identities` المسموح بها
  /// بـRLS (لا يرى الحساب إلا صفّه هو). يُستعمل عندما تفشل دالة `is_owner()`
  /// (نسخة قديمة من الكاش/الدالة) فيبقى التحقق ممكناً من نفس الخادم.
  ///
  /// تعيد هوية المالك المرتبطة بالجلسة، أو null إذا لم يكن للحساب صف.
  /// أي فشل شبكة/مصادقة يُرمى ليقرّره المستدعي (لا يُفسَّر كـ«ليس مالكاً»).
  Future<String?> fetchOwnerIdentity({required String accessToken}) async {
    final result = await _send(
      'GET',
      _uri('/rest/v1/owner_identities', <String, String>{
        'select': 'user_id',
        'limit': '1',
      }),
      headers: <String, String>{
        ..._baseHeaders,
        if (accessToken.isNotEmpty) 'Authorization': 'Bearer $accessToken',
      },
    );
    final items = result['items'];
    if (items is! List) return null;
    for (final row in items) {
      if (row is Map) {
        final value = row['user_id'];
        if (value is String && value.isNotEmpty) return value;
      }
    }
    return null;
  }

  Future<List<Map<String, Object?>>> pullOps({
    required SupabaseSession session,
    String? sinceHlc,
  }) async {
    final query = <String, String>{
      'select': '*',
      'user_id': 'eq.${session.userId}',
      'order': 'hlc.asc',
      if (sinceHlc != null && sinceHlc.isNotEmpty) 'hlc': 'gt.$sinceHlc',
    };
    final result = await _send(
      'GET',
      _uri('/rest/v1/ops', query),
      headers: _auth(session),
    );
    final items = (result['items'] as List?) ?? const <Object?>[];
    return items.map((e) => (e as Map).cast<String, Object?>()).toList(growable: false);
  }
}

/// نقل مزامنة فوق العميل الحقيقي — يطبّق عقد [SyncTransport].
///
/// الحمولة المرفوعة هي `ciphertext` فقط: العميل يشفّر قبل الإرسال، والخادم
/// لا يملك المفتاح. الحقول العلنية (op_id, hlc, device_id) لازمة للترتيب فقط.
class SupabaseSyncTransport implements SyncTransport {
  SupabaseSyncTransport({
    required this.client,
    required this.session,
    required this.seal,
    required this.open,
  });

  final SupabaseRestClient client;

  /// جلسة قابلة للتحديث: الخادم قد يجدّد التوكن أثناء العمل.
  SupabaseSession session;

  /// يشفّر الحمولة قبل الرفع (يملك المفتاح الرئيسي).
  final String Function(Map<String, Object?> payload) seal;

  /// يفك تشفير الحمولة عند الجلب.
  final Map<String, Object?> Function(String ciphertext) open;

  @override
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  }) async {
    final rows = <Map<String, Object?>>[];
    final accepted = <String>{};
    for (final op in ops) {
      // كل ما هو مالي أو بنيوي يدخل داخل الشيفرة: اسم الجدول ومفتاح الصف أيضاً.
      final envelope = <String, Object?>{
        'entity': op['entity'],
        'entity_key': op['entity_key'],
        'op_type': op['op_type'],
        'op_group': op['op_group'],
        'payload': op['payload'],
      };
      // نطاق العملية (عمود إضافي على الخادم): يُمكّن حرس قاعدة البيانات من
      // رفض عمليات صفحات المالك لحساب غير مالك (42501) قبل حفظها.
      final entity = (op['entity'] as String?) ?? '';
      final domain = entity.startsWith('plate_')
          ? 'owner_plates'
          : entity.startsWith('goods_')
              ? 'owner_goods'
              : null;
      rows.add(<String, Object?>{
        'op_id': op['op_id'],
        'device_id': op['device_id'],
        'hlc': op['hlc'],
        'ciphertext': seal(envelope),
        'created_at': op['created_at'] ?? DateTime.now().toUtc().toIso8601String(),
        if (domain != null) 'domain': domain,
      });
      accepted.add(op['op_id'] as String);
    }
    await client.pushOps(session: session, rows: rows);
    return accepted;
  }

  @override
  Future<PullResult> pull({
    required String userId,
    String? sinceHlc,
  }) async {
    final rows = await client.pullOps(session: session, sinceHlc: sinceHlc);
    final out = <Map<String, Object?>>[];
    final unreadable = <String>[];

    for (final row in rows) {
      final hlc = row['hlc'];
      final hlcText = hlc is String ? hlc : '';

      final cipher = row['ciphertext'];
      if (cipher is! String) {
        // ميتاداتا ناقصة: لا نستطيع فتحها ولا تجاهلها — تُحجب عن المؤشّر.
        if (hlcText.isNotEmpty) unreadable.add(hlcText);
        continue;
      }

      try {
        final envelope = open(cipher);
        out.add(<String, Object?>{
          'op_id': row['op_id'],
          'device_id': row['device_id'],
          'hlc': hlc,
          'entity': envelope['entity'],
          'entity_key': envelope['entity_key'],
          'op_type': envelope['op_type'],
          'op_group': envelope['op_group'],
          'payload': envelope['payload'],
          'created_at': row['created_at'] ?? '',
        });
      } catch (_) {
        // عملية واحدة لا تُفتح يجب ألا تُسقط الجولة كلها. تُعاد محجوبة
        // كي يُعاد جلبها بعد إصلاح السبب، ولا يتقدّم المؤشّر فوقها.
        if (hlcText.isNotEmpty) unreadable.add(hlcText);
      }
    }

    return PullResult(rows: out, unreadableHlcs: unreadable);
  }
}
