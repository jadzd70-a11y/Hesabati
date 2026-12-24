/// نصوص صفحتي المالك (عربي/فرنسي) — مستقلة عن جدول `S` كي لا تتغيّر نصوص
/// بقية الصفحات.
library;

import '../../core/i18n.dart';

String ot(String ar, String fr) =>
    AppLanguage.instance.value == AppLang.ar ? ar : fr;

class OS {
  static String get platesTitle => ot('لوحة ترقيم السيارات', 'Plaques d’immatriculation');
  static String get platesNav => ot('الترقيم', 'Plaques');
  static String get goodsTitle => ot('السلع', 'Marchandises');
  static String get goodsNav => ot('السلع', 'Stock');
  static String get ownerOnly => ot('خاصّة بمالك التطبيق', 'Réservé au propriétaire');

  // حالات
  static String get paid => ot('مدفوع بالكامل', 'Payé en totalité');
  static String get deposit => ot('تسبيق', 'Acompte');
  static String get unpaid => ot('غير مدفوع', 'Non payé');
  static String get available => ot('متوفر', 'Disponible');
  static String get outOfStock => ot('نفد المخزون', 'Rupture');
  static String get lowStock => ot('مخزون منخفض', 'Stock faible');

  // الجودة
  static String get frenchLayer => ot('طبع قشر فرنسية', 'Impression française');
  static String get germanLayer => ot('طبع قشر ألمانية', 'Impression allemande');
  static String get germanPaint => ot('صباغة ألمانية', 'Peinture allemande');
  static String get frenchPaint => ot('صباغة فرنسية', 'Peinture française');

  // حقول
  static String get customer => ot('اسم الزبون', 'Nom du client');
  static String get cin => ot('رقم البطاقة الوطنية', 'CIN');
  static String get plateNo => ot('رقم لوحة السيارة', 'Numéro de plaque');
  static String get quality => ot('نوع الجودة', 'Qualité');
  static String get total => ot('الثمن الإجمالي', 'Prix total');
  static String get paidAmount => ot('المبلغ المدفوع', 'Montant payé');
  static String get remaining => ot('المبلغ المتبقي', 'Reste');
  static String get payStatus => ot('حالة الأداء', 'Statut de paiement');
  static String get date => ot('التاريخ', 'Date');
  static String get notes => ot('ملاحظات', 'Remarques');
  static String get search => ot('بحث بالاسم أو CIN أو رقم اللوحة', 'Recherche : nom, CIN ou plaque');

  // السلع
  static String get productName => ot('اسم المنتوج', 'Nom du produit');
  static String get category => ot('التصنيف', 'Catégorie');
  static String get purchasePrice => ot('ثمن الشراء', 'Prix d’achat');
  static String get salePrice => ot('ثمن البيع', 'Prix de vente');
  static String get qty => ot('الكمية', 'Quantité');
  static String get description => ot('الوصف', 'Description');
  static String get images => ot('الصور', 'Photos');
  static String get addImages => ot('إضافة صور', 'Ajouter des photos');
  static String get setMainImage => ot('تعيين صورة رئيسية', 'Définir comme principale');
  static String get mainImage => ot('رئيسية', 'Principale');
  static String get updateQty => ot('تحديث الكمية', 'Mettre à jour la quantité');
  static String get newQty => ot('الكمية الجديدة', 'Nouvelle quantité');
  static String get lowStockAlert => ot('تنبيه المخزون المنخفض', 'Seuil d’alerte');
  static String get searchGoods => ot('بحث باسم المنتوج', 'Rechercher un produit');
  static String get all => ot('الكل', 'Tout');
  static String get noImages => ot('لا توجد صور بعد', 'Aucune photo');

  // إحصاءات
  static String get count => ot('عدد العمليات', 'Opérations');
  static String get sales => ot('مجموع المبيعات', 'Total ventes');
  static String get collected => ot('المقبوض', 'Encaissé');
  static String get outstanding => ot('المتبقي', 'Restant');
  static String get products => ot('عدد المنتجات', 'Produits');
  static String get totalQty => ot('إجمالي الكمية', 'Quantité totale');
  static String get stockValue => ot('قيمة المخزون', 'Valeur du stock');
  static String get salesValue => ot('قيمة البيع (مرجعي)', 'Valeur de vente (réf.)');

  // فترات
  static String get periodAll => ot('الكل', 'Tout');
  static String get periodToday => ot('اليوم', 'Aujourd’hui');
  static String get periodWeek => ot('7 أيام', '7 jours');
  static String get periodMonth => ot('هذا الشهر', 'Ce mois');
  static String get periodCustom => ot('مخصّص', 'Personnalisé');

  // أفعال
  static String get newOperation => ot('عملية جديدة', 'Nouvelle opération');
  static String get editOperation => ot('تعديل العملية', 'Modifier l’opération');
  static String get deleteOperation => ot('حذف العملية', 'Supprimer l’opération');
  static String get deleteConfirm => ot(
        'هل أنت متأكد من الحذف؟ لا يمكن التراجع.',
        'Confirmer la suppression ? Action irréversible.',
      );
  static String get payments => ot('سجل الأداءات', 'Historique des paiements');
  static String get addPayment => ot('إضافة دفعة', 'Ajouter un paiement');
  static String get paymentAmount => ot('مبلغ الدفعة', 'Montant du paiement');
  static String get noResults => ot('لا توجد نتائج', 'Aucun résultat');
  static String get details => ot('تفاصيل العملية', 'Détails');
  static String get newProduct => ot('منتوج جديد', 'Nouveau produit');
  static String get editProduct => ot('تعديل المنتوج', 'Modifier le produit');
  static String get deleteProduct => ot('حذف المنتوج', 'Supprimer le produit');
  static String get stockMoves => ot('حركات المخزون', 'Mouvements de stock');
  static String get saved => ot('تم الحفظ', 'Enregistré');
  static String get requiredField => ot('هذا الحقل مطلوب', 'Champ obligatoire');
  static String get pickQuality => ot('اختر نوع الجودة', 'Choisir la qualité');

  // R55 — تصميم الصفحتين والملخّصات
  static String get newOperationFull => ot('إضافة عملية جديدة', 'Nouvelle opération');
  static String get totalAll => ot('المجموع الكلي', 'Total général');
  static String get fromDate => ot('من تاريخ', 'Du');
  static String get toDate => ot('إلى تاريخ', 'Au');
  static String get qualityShort => ot('نوع اللوحة', 'Type');
  static String get clearDates => ot('كل الفترات', 'Toutes les dates');
  static String get totalOperations => ot('إجمالي العمليات', 'Total opérations');
  static String get operationUnit => ot('عملية', 'opérations');
  static String get totalGoods => ot('إجمالي السلع', 'Total articles');
  static String get goodsUnit => ot('سلعة', 'articles');
  static String get stockStatus => ot('حالة المخزون', 'Stock');
  static String get edit => ot('تعديل', 'Modifier');
  static String get delete => ot('حذف', 'Supprimer');
  static String get statsTitle => ot('إحصاءات', 'Statistiques');
  static String get statsScope => ot('الفترة', 'Période');
  static String get today => ot('اليوم', 'Aujourd’hui');
  static String get thisMonth => ot('هذا الشهر', 'Ce mois');
  static String get thisYear => ot('هذه السنة', 'Cette année');
  static String get searchGoodsShort => ot('بحث عن سلعة…', 'Rechercher un article…');
  static String get searchHint => ot('بحث', 'Rechercher');
  static String get addProduct => ot('إضافة منتوج', 'Ajouter un produit');
  static String get newProductFull => ot('إضافة منتوج جديد', 'Nouveau produit');
  static String get type => ot('النوع', 'Type');
}
