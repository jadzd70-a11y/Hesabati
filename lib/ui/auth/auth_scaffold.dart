import 'package:flutter/material.dart';

import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../widgets.dart';

/// غلاف شاشات المصادقة — خلفية الزمردي الداكن + الشعار الذهبي
class AuthScaffold extends StatelessWidget {
  final Widget card;
  final VoidCallback? onBack;
  const AuthScaffold({super.key, required this.card, this.onBack});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(gradient: kBrandGradientDeep),
        child: Stack(
          children: [
            // زخارف ذهبية خفيفة
            Positioned(
              top: -60,
              right: -60,
              child: Container(
                width: 220,
                height: 220,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: kGold.withValues(alpha: 0.10),
                ),
              ),
            ),
            Positioned(
              bottom: -80,
              left: -70,
              child: Container(
                width: 260,
                height: 260,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: kGold.withValues(alpha: 0.08),
                ),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  Align(
                    alignment: AlignmentDirectional.topEnd,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (onBack != null)
                            IconButton(
                              onPressed: onBack,
                              icon: const Icon(Icons.arrow_forward_rounded, color: kIvory),
                            ),
                          const LanguageToggle(),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(22, 4, 22, 22),
                      child: Column(
                        children: [
                          const SizedBox(height: 6),
                          const AppLogo(size: 104),
                          const SizedBox(height: 12),
                          const Text(
                            'Hesabati',
                            style: TextStyle(
                              color: kIvory,
                              fontSize: 34,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.1,
                            ),
                          ),
                          const Text(
                            'حساباتي',
                            style: TextStyle(
                              color: kGold,
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            S.appTagline,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: kIvory.withValues(alpha: 0.85),
                              fontSize: 12.5,
                            ),
                          ),
                          const SizedBox(height: 16),
                          card,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
