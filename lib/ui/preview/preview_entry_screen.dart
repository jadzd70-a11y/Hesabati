import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../widgets.dart';

/// شاشة دخول وضع المعاينة المحلي: واضحة، بلا Gmail ولا كلمة مرور ولا إنترنت.
class PreviewEntryScreen extends StatefulWidget {
  /// يفتح الجلسة المحلية (حساب محلي + قاعدة محلية) ثم ينتقل للتطبيق.
  final Future<void> Function() onEnter;

  const PreviewEntryScreen({super.key, required this.onEnter});

  @override
  State<PreviewEntryScreen> createState() => _PreviewEntryScreenState();
}

class _PreviewEntryScreenState extends State<PreviewEntryScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _enter() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onEnter();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return Scaffold(
      backgroundColor: appBg(c),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: kEmerald,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: kGold.withValues(alpha: 0.65), width: 1.4),
                  ),
                  child: const Icon(Icons.science_rounded, size: 44, color: kGoldLight),
                ),
                const SizedBox(height: 16),
                Text(
                  'وضع المعاينة المحلي',
                  style: TextStyle(
                      fontSize: 20, fontWeight: FontWeight.w900, color: appText(c)),
                ),
                const SizedBox(height: 6),
                Text(
                  'نسخة تجريبية مستقلة — ليست النسخة الرسمية',
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700, color: appMuted(c)),
                ),
                const SizedBox(height: 18),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: appSurface(c),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: appBorder(c)),
                  ),
                  child: Column(
                    children: <Widget>[
                      _line(c, Icons.wifi_off_rounded, 'بلا إنترنت وبلا خادم: لا Supabase ولا مزامنة.'),
                      _line(c, Icons.person_outline_rounded,
                          'بلا Gmail وبلا كلمة مرور: حساب معاينة محلي جاهز.'),
                      _line(c, Icons.save_rounded,
                          'البيانات تُحفظ على هذا الجهاز وتبقى بعد إغلاق التطبيق.'),
                      _line(c, Icons.lock_outline_rounded,
                          'لا تُلمس حساباتك الرسمية ولا بياناتها إطلاقاً.'),
                      _line(c, Icons.key_rounded,
                          'هوية مالك محلية للتجربة تُظهر لوحة الترقيم والسلع والتقارير.'),
                    ],
                  ),
                ),
                if (_error != null) ...<Widget>[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: appBad(c), fontSize: 11.5, height: 1.5),
                  ),
                ],
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: kEmerald,
                      foregroundColor: kGoldLight,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: _busy ? null : _enter,
                    child: _busy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2, color: kGoldLight),
                          )
                        : const Text(
                            'الدخول إلى المعاينة',
                            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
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

  Widget _line(BuildContext c, IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 16, color: kGold),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 11.5, height: 1.5, color: appText(c)),
            ),
          ),
        ],
      ),
    );
  }
}
