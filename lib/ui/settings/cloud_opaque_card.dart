import 'package:flutter/material.dart';

import '../../data/cloud_account_manager.dart';
import '../../data/cloud_state.dart';
import '../../data/opaque_account_service.dart';
import '../../data/opaque_ffi_client.dart';
import '../../data/remote_auth.dart';
import '../../sync/http_transport.dart';

/// بطاقة «الحساب السحابي» — محلي افتراضي، وسحابي بطلب صريح من المستخدم.
///
/// لا تُغيّر أي شاشة مالية، ولا تمسّ الحساب المحلي أو PIN.
/// الحالات المعروضة صريحة: محلي فقط · بانتظار حفظ المفتاح · جاهز.
class CloudOpaqueCard extends StatefulWidget {
  const CloudOpaqueCard({
    super.key,
    this.managerFactory,
    this.config = SupabaseConfig.fromEnvironment,
    this.pendingOps,
  });

  /// يُمرَّر في الاختبارات. في التطبيق يُبنى تلقائياً عند أول استخدام.
  final CloudAccountManager Function()? managerFactory;
  final SupabaseConfig config;

  /// عدد العمليات المنتظرة — يُعرض كما هو، بلا تجميل.
  final Future<int> Function()? pendingOps;

  @override
  State<CloudOpaqueCard> createState() => _CloudOpaqueCardState();
}

class _CloudOpaqueCardState extends State<CloudOpaqueCard> {
  final TextEditingController _user = TextEditingController();
  final TextEditingController _password = TextEditingController();

  CloudAccountManager? _manager;
  CloudSnapshot? _snapshot;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _manager = widget.managerFactory?.call();
    _refresh();
  }

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  CloudAccountManager? _ensureManager() {
    if (_manager != null) return _manager;
    if (!widget.config.isConfigured) return null;
    final service = OpaqueAccountService(
      remote: RemoteAuth(projectUrl: widget.config.url),
      opaque: OpaqueFfiClient(),
    );
    _manager = CloudAccountManager(
      service: service,
      codec: CloudStateCodec(SecureCloudStore()),
    );
    return _manager;
  }

  Future<void> _refresh() async {
    final m = _ensureManager();
    if (m == null) {
      if (mounted) setState(() => _snapshot = const CloudSnapshot(state: CloudState.localOnly));
      return;
    }
    final pending = widget.pendingOps == null ? 0 : await widget.pendingOps!();
    final s = await m.snapshot(pendingOps: pending);
    if (mounted) setState(() => _snapshot = s);
  }

  Future<void> _run(Future<CloudSnapshot> Function(CloudAccountManager) action) async {
    final m = _ensureManager();
    if (m == null) {
      setState(() => _error = 'cloud_not_configured');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      final s = await action(m);
      if (mounted) setState(() => _snapshot = s);
    } on CloudError catch (e) {
      if (mounted) setState(() => _error = e.code);
    } catch (_) {
      if (mounted) setState(() => _error = 'network_error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _stateLabel(CloudState s) => switch (s) {
        CloudState.localOnly => 'محلي فقط',
        CloudState.cloudSetupPending => 'بانتظار حفظ المفتاح',
        CloudState.cloudReady => 'جاهز',
      };

  Color _stateColor(CloudState s) => switch (s) {
        CloudState.localOnly => Colors.grey,
        CloudState.cloudSetupPending => Colors.orange,
        CloudState.cloudReady => Colors.green,
      };

  String _errorText(String code) => switch (code) {
        'wrap_not_uploaded' =>
          'أُنشئ الحساب السحابي لكن مفتاحك لم يُحفظ بعد. بياناتك المحلية سليمة. أعد المحاولة.',
        'local_key_unavailable' => 'تعذّر فتح مفتاحك المحلي — تحقق من كلمة المرور.',
        'local_keys_missing' => 'لا توجد حزمة مفاتيح محلية لهذا الحساب.',
        'credentials_rejected' => 'كلمة المرور غير صحيحة.',
        'setup_pending_use_retry' => 'المرحلة ناقصة: استخدم «إعادة المحاولة».',
        'wrap_not_verified' => 'لم نتمكن من التحقق من حفظ المفتاح. أعد المحاولة.',
        'cloud_not_configured' => 'لم يُضبط عنوان السحابة في هذه النسخة.',
        _ => 'تعذّر إكمال العملية. لم تُفقد أي بيانات محلية.',
      };

  @override
  Widget build(BuildContext context) {
    final s = _snapshot ?? const CloudSnapshot(state: CloudState.localOnly);
    final ffiUnavailable = !widget.config.isConfigured;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.cloud_outlined, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('الحساب السحابي',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _stateColor(s.state).withAlpha(38),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(_stateLabel(s.state),
                      style: TextStyle(
                          fontSize: 11.5, color: _stateColor(s.state), fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (s.state == CloudState.cloudReady) ...[
              Text('الحساب: ${s.user ?? "-"}', style: const TextStyle(fontSize: 12.5)),
              Text(
                s.lastSyncAt == null
                    ? 'لم تُسجَّل مزامنة ناجحة بعد'
                    : 'آخر مزامنة ناجحة: ${s.lastSyncAt!.toLocal().toString().substring(0, 16)}',
                style: const TextStyle(fontSize: 12.5),
              ),
              Builder(builder: (_) {
                final line = CloudStatusLine.of(
                  state: s.state,
                  pendingOps: widget.pendingOps == null ? null : s.pendingOps,
                );
                if (line == null) return const SizedBox.shrink();
                final unknown = widget.pendingOps == null;
                return Text(
                  line,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: unknown
                        ? Colors.grey
                        : (s.pendingOps == 0 ? Colors.green : Colors.orange),
                  ),
                );
              }),
            ] else if (s.state == CloudState.cloudSetupPending) ...[
              const Text(
                'الحساب السحابي موجود لكن غلاف المفتاح لم يُحفظ. '
                'لا يمكن استرجاع الحساب على جهاز آخر قبل اكتمال هذه الخطوة.',
                style: TextStyle(fontSize: 12.5, color: Colors.orange),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _password,
                obscureText: true,
                decoration: const InputDecoration(
                    labelText: 'كلمة المرور', isDense: true, border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: _busy
                    ? null
                    : () => _run((m) => m.retry(
                          user: s.user ?? _user.text.trim(),
                          password: _password.text,
                        )),
                child: Text(_busy ? 'جارٍ…' : 'إعادة المحاولة'),
              ),
            ] else ...[
              const Text(
                'التطبيق يعمل محلياً بالكامل. تفعيل السحابة اختياري، ويُبقي بياناتك مشفرة قبل الإرسال.',
                style: TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 8),
              if (ffiUnavailable)
                const Text('لم يُضبط عنوان السحابة في هذه النسخة.',
                    style: TextStyle(fontSize: 12, color: Colors.grey))
              else ...[
                TextField(
                  controller: _user,
                  decoration: const InputDecoration(
                      labelText: 'اسم الحساب', isDense: true, border: OutlineInputBorder()),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _password,
                  obscureText: true,
                  decoration: const InputDecoration(
                      labelText: 'كلمة المرور', isDense: true, border: OutlineInputBorder()),
                ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _run((m) => m.enable(
                            user: _user.text.trim(),
                            password: _password.text,
                          )),
                  child: Text(_busy ? 'جارٍ…' : 'تفعيل الحساب السحابي'),
                ),
              ],
            ],
            if (s.state == CloudState.cloudReady)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          await _ensureManager()?.signOut();
                          await _refresh();
                        },
                  child: const Text('إيقاف السحابة على هذا الجهاز'),
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_errorText(_error!),
                  style: const TextStyle(fontSize: 12.5, color: Colors.red)),
              TextButton(
                onPressed: _busy ? null : () => _run((m) => m.snapshot()),
                child: const Text('تحديث الحالة'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
