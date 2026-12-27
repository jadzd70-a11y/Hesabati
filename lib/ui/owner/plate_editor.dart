
import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../data/plates_repository.dart';
import 'owner_strings.dart';

String qualityLabelAr(PlateQuality q) => switch (q) {
      PlateQuality.frenchLayer => ot('طبع قشر فرنسية', 'Pellicule FR'),
      PlateQuality.germanLayer => ot('طبع قشر ألمانية', 'Pellicule DE'),
      PlateQuality.germanPaint => ot('صباغة ألمانية', 'Peinture DE'),
      PlateQuality.frenchPaint => ot('صباغة فرنسية', 'Peinture FR'),
    };

String vehicleLabelAr(PlateVehicle v) => switch (v) {
      PlateVehicle.car => ot('لوحة سيارة', 'Voiture'),
      PlateVehicle.motorcycle => ot('لوحة دراجة نارية', 'Moto'),
    };

String cageLabelAr(PlateCage g) => switch (g) {
      PlateCage.none => ot('بدون كاج', 'Sans cage'),
      PlateCage.carNormal => ot('كاج سيارة', 'Cage voiture'),
      PlateCage.motorcycleNormal => ot('كاج دراجة', 'Cage moto'),
      PlateCage.logo => ot('كاج بلوغو', 'Cage logo'),
    };

IconData cageIcon(PlateCage g) => switch (g) {
      PlateCage.none => Icons.do_not_disturb_alt_rounded,
      PlateCage.carNormal => Icons.directions_car_filled_rounded,
      PlateCage.motorcycleNormal => Icons.two_wheeler_rounded,
      PlateCage.logo => Icons.workspace_premium_rounded,
    };

/// محرّر عملية الترقيم — نفس تصميم المرجع: تبويب المركبة، معاينة اللوحة،
/// نوع اللوحة (عادية/بلوغو)، الكاج، خدمة التركيب، مواد من المخزون، وحساب السعر.
class PlateSettingsSheet extends StatefulWidget {
  final PlatesRepository repo;
  const PlateSettingsSheet({super.key, required this.repo});

  @override
  State<PlateSettingsSheet> createState() => _PlateSettingsSheetState();
}

class _PlateSettingsSheetState extends State<PlateSettingsSheet> {
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: appDivider(c),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            ot('منتجات الترقيم تُدار من «السلع»', 'Les produits sont gérés dans Stocks'),
            style: TextStyle(
                fontSize: 14, fontWeight: FontWeight.w900, color: appText(c)),
          ),
          const SizedBox(height: 8),
          Text(
            ot(
              'اللوحات، الكاجات، الشعارات والبراغي كلها منتجات في صفحة «السلع» بنفس '
              'المعرّف والكمية والسعر. هذا يعرضها هنا مباشرة ويمنع أي مخزون مكرر. '
              'لتعديل صنف أو إضافة شعار: صفحة السلع ← إدارة الأصناف.',
              'Tous les produits sont gérés dans la page Stocks.',
            ),
            style: TextStyle(fontSize: 11.5, color: appMuted(c), height: 1.6),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(ot('حسناً', 'OK')),
            ),
          ),
        ],
      ),
    );
  }
}
