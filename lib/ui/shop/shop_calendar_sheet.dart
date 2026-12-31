import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/shop_repository.dart';

/// اسم سبب التوقف بالعربية (رموز البيانات تبقى ثابتة).
String shopStopReasonLabel(String reason) {
  switch (reason) {
    case kShopStopWeekly:
      return 'عطلة أسبوعية (الأحد)';
    case kShopStopHoliday:
      return 'عطلة';
    case kShopStopSick:
      return 'مرض';
    case kShopStopSpecial:
      return 'ظرف خاص';
    case kShopStopOther:
      return 'سبب آخر';
    default:
      return 'توقف';
  }
}

/// لوحة إعدادات تقويم المحل: تأخير التاريخ بيوم + إدارة أيام التوقف.
///
/// كل التغييرات محلية وغير مالية؛ لا تُنشئ يوماً ولا حركة ولا رصيداً.
Future<bool?> showShopCalendarSheet(
  BuildContext context, {
  required ShopRepository shop,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => ShopCalendarSheet(shop: shop),
  );
}

class ShopCalendarSheet extends StatefulWidget {
  final ShopRepository shop;
  const ShopCalendarSheet({super.key, required this.shop});

  @override
  State<ShopCalendarSheet> createState() => ShopCalendarSheetState();
}

class ShopCalendarSheetState extends State<ShopCalendarSheet> {
  bool _loading = true;
  bool _changed = false;
  int _offset = 0;
  DateTime _opToday = DateTime.now();
  List<ShopStopDay> _stops = <ShopStopDay>[];

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// إعادة تحميل الإعدادات (تُستعمل أيضاً من الاختبارات بعد عمليات Async).
  Future<void> reload() => _load();

  Future<void> _load() async {
    final offset = await widget.shop.dateOffsetDays();
    final opToday = await widget.shop.operationalToday();
    final stops = await widget.shop.manualStopDays();
    if (!mounted) return;
    setState(() {
      _offset = offset;
      _opToday = opToday;
      _stops = stops;
      _loading = false;
    });
  }

  Future<void> _toggleDelay(bool value) async {
    try {
      await widget.shop.setDateOffsetDays(value ? 1 : 0);
      _changed = true;
      await _load();
    } catch (e) {
      if (mounted) showSnack(context, e.toString(), isError: true);
    }
  }

  Future<void> _addStop() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _opToday,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 2, 12, 31),
      helpText: 'اختر يوم التوقف',
    );
    if (picked == null || !mounted) return;
    if (picked.weekday == DateTime.sunday) {
      showSnack(context, 'الأحد عطلة أسبوعية تلقائية — لا يحتاج تسجيلاً.',
          isError: true);
      return;
    }
    final result = await _askReason();
    if (result == null || !mounted) return;
    try {
      await widget.shop.markStopDay(
        date: isoDate(picked),
        reason: result.$1,
        note: result.$2,
      );
      _changed = true;
      await _load();
      if (mounted) {
        showSnack(context, 'تم تسجيل ${formatDateLong(picked)} كيوم توقف.');
      }
    } catch (e) {
      if (mounted) showSnack(context, e.toString(), isError: true);
    }
  }

  Future<(String, String?)?> _askReason() async {
    String selected = kShopStopHoliday;
    final note = TextEditingController();
    return showDialog<(String, String?)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final needsNote = selected == kShopStopOther;
          final canSave = !needsNote || note.text.trim().isNotEmpty;
          return AlertDialog(
            title: const Text('سبب يوم التوقف'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final reason in kShopStopReasons)
                    ListTile(
                      key: Key('stop_reason_$reason'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        selected == reason
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded,
                        color: selected == reason ? kEmerald : const Color(0xFF8B8574),
                        size: 20,
                      ),
                      title: Text(shopStopReasonLabel(reason)),
                      onTap: () => setDialogState(() => selected = reason),
                    ),
                  if (needsNote)
                    TextField(
                      key: const Key('stop_note_field'),
                      controller: note,
                      maxLength: 80,
                      decoration: const InputDecoration(
                        labelText: 'اكتب التوضيح',
                        hintText: 'مثال: إغلاق المحل للصيانة',
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                key: const Key('save_stop_day'),
                onPressed: canSave
                    ? () => Navigator.of(ctx).pop(
                          (selected, needsNote ? note.text.trim() : null),
                        )
                    : null,
                child: const Text('تسجيل التوقف'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _removeStop(String date) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إلغاء يوم التوقف؟'),
        content: Text('سيعود ${formatDateLong(DateTime.parse(date))} يوماً عادياً. '
            'لن يُنشأ أو يُحذف أي سجل مالي.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            key: const Key('confirm_remove_stop'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('إلغاء التوقف'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await widget.shop.clearStopDay(date);
    _changed = true;
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.88;
    return Container(
      key: const Key('shop_calendar_sheet'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: const BoxDecoration(
        color: kIvory,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: _loading
            ? const SizedBox(
                height: 220,
                child: Center(child: CircularProgressIndicator(color: kEmerald)),
              )
            : ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                children: [
                  Center(
                    child: Container(
                      width: 44,
                      height: 4,
                      decoration: BoxDecoration(
                        color: const Color(0xFFD8D2BF),
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Row(
                    children: [
                      Icon(Icons.event_note_rounded, color: kEmerald),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'تقويم المحل وأيام التوقف',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'إعدادات صفحة المحل فقط — لا تغيّر تاريخ الهاتف أو باقي الصفحات.',
                    style: TextStyle(fontSize: 11.5, color: Color(0xFF6B6656), height: 1.4),
                  ),
                  const SizedBox(height: 14),
                  Material(
                    color: Colors.white,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: const BorderSide(color: Color(0xFFE4DEC9)),
                    ),
                    child: SwitchListTile(
                      key: const Key('shop_delay_switch'),
                      value: _offset == 1,
                      onChanged: _toggleDelay,
                      title: const Text('تأخير تاريخ المحل بيوم واحد',
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
                      subtitle: Text(
                        'التاريخ التشغيلي الآن: ${formatDateLong(_opToday)}'
                        '${_offset == 1 ? ' (متأخر يوماً عن التاريخ الحقيقي)' : ' (مطابق للتاريخ الحقيقي)'}',
                        style: const TextStyle(fontSize: 11.5, height: 1.45),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Expanded(
                        child: Text('أيام التوقف',
                            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900)),
                      ),
                      SizedBox(
                        width: 116,
                        height: 38,
                        child: FilledButton.tonalIcon(
                          key: const Key('add_stop_day'),
                          onPressed: _addStop,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('إضافة', maxLines: 1),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF7E6),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: kGold.withValues(alpha: 0.4)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.weekend_rounded, color: Color(0xFF8A6D1B), size: 20),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'الأحد عطلة أسبوعية تلقائية — لا يحتاج تسجيلاً ولا يُنشئ رصيداً.',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, height: 1.4),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (_stops.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('لا توجد أيام توقف يدوية.',
                          style: TextStyle(fontSize: 12, color: Color(0xFF6B6656))),
                    )
                  else
                    ..._stops.map((stop) {
                      final date = DateTime.tryParse(stop.date);
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFE4DEC9)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.pause_circle_outline_rounded,
                                color: Color(0xFF8A6D1B), size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    date == null ? stop.date : formatDateLong(date),
                                    style: const TextStyle(
                                        fontSize: 12.5, fontWeight: FontWeight.w800),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    shopStopReasonLabel(stop.reason) +
                                        (stop.note == null || stop.note!.isEmpty
                                            ? ''
                                            : ' — ${stop.note}'),
                                    style: const TextStyle(
                                        fontSize: 11, color: Color(0xFF6B6656)),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              key: Key('remove_stop_${stop.date}'),
                              tooltip: 'إلغاء التوقف',
                              onPressed: () => _removeStop(stop.date),
                              icon: const Icon(Icons.close_rounded,
                                  size: 19, color: Color(0xFF8C1D18)),
                            ),
                          ],
                        ),
                      );
                    }),
                  const SizedBox(height: 12),
                  FilledButton(
                    key: const Key('shop_calendar_done'),
                    onPressed: () => Navigator.of(context).pop(_changed),
                    style: FilledButton.styleFrom(
                      backgroundColor: kEmerald,
                      foregroundColor: kWhite,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                    child: const Text('تم'),
                  ),
                ],
              ),
      ),
    );
  }
}
