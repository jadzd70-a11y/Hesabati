/// مربّع «بيانات مالية من حساب سابق» — يعرض **مصدر** الأرقام المعروضة أولاً،
/// ثم يمنح المستخدم قراراً صريحاً واحداً من ثلاثة:
/// 1) تصفير البيانات المالية القديمة والبدء من 0.00 (يحفظ الحساب والجلسة والمفاتيح)
/// 2) الاحتفاظ بها وربطها بالحساب الحالي
/// 3) الإلغاء (لا يتغيّر شيء)
library;

import 'package:flutter/material.dart';

import '../../core/i18n.dart';
import '../../data/app_database.dart';
import '../../data/financial_scope.dart';

/// قرار المستخدم في نطاق البيانات المحلية.
enum ScopeDecision { wipe, keep, cancel }

Future<ScopeDecision> showFinancialResetDialog(
  BuildContext context, {
  required DatabaseService service,
  bool allowKeep = true,
  String? titleOverride,
  String? introOverride,
}) async {
  final arabic = AppLanguage.instance.value == AppLang.ar;
  final db = await service.database;
  final audit = await FinancialScope.audit(db);
  final lines = FinancialScope.reportLines(audit, arabic: arabic);

  if (!context.mounted) return ScopeDecision.cancel;

  final decision = await showDialog<ScopeDecision>(
    context: context,
    barrierDismissible: false,
    builder: (context) {
      final theme = Theme.of(context);
      return AlertDialog(
        title: Text(titleOverride ??
            (arabic ? 'بيانات مالية من حساب سابق' : 'Données d’un compte précédent')),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  introOverride ??
                      (arabic
                          ? 'دفتر هذا الجهاز واحد لكل تثبيت، ولا يُربط تلقائياً بالحساب '
                              'السحابي. الأرقام التي تراها الآن موجودة على الهاتف من الحساب '
                              'السابق — وليست في السحابة (السحابة فارغة).'
                          : 'Le carnet de cet appareil est unique par installation et n’est pas '
                              'rattaché automatiquement au compte cloud. Les chiffres affichés '
                              'proviennent de l’appareil (compte précédent), pas du cloud (vide).'),
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                Text(
                  arabic ? 'مصادر الأرقام على هذا الجهاز:' : 'Sources sur cet appareil :',
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 6),
                if (lines.isEmpty)
                  Text(arabic ? '• لا توجد بيانات مالية محلية' : '• Aucune donnée locale')
                else
                  ...lines.map((l) => Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(l, style: theme.textTheme.bodySmall),
                      )),
                const SizedBox(height: 12),
                Text(
                  arabic
                      ? 'التصفير يحذف: الحركات المالية، الأرصدة الافتتاحية، طابور الرفع، '
                          'سجل التغييرات، وسجل التدقيق. ويحفظ: حساب Gmail والجلسة والمفاتيح '
                          'ومعرّف الجهاز واللغة والمظهر. لا رجعة بعد التأكيد.'
                      : 'L’effacement supprime : mouvements, soldes d’ouverture, file d’envoi, '
                          'historique et journal. Il conserve : le compte Gmail, la session, '
                          'les clés, l’identifiant d’appareil, la langue et le thème.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(ScopeDecision.cancel),
            child: Text(arabic ? 'إلغاء' : 'Annuler'),
          ),
          if (allowKeep)
            TextButton(
              onPressed: () => Navigator.of(context).pop(ScopeDecision.keep),
              child: Text(arabic ? 'الاحتفاظ بها وربطها بالحساب' : 'Conserver et rattacher'),
            ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(ScopeDecision.wipe),
            child: Text(arabic ? 'تصفير والبدء من 0.00' : 'Effacer et repartir de 0,00'),
          ),
        ],
      );
    },
  );
  return decision ?? ScopeDecision.cancel;
}
