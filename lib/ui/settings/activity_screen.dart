import 'package:flutter/material.dart';

import '../../data/activity_repository.dart';
import '../../data/app_database.dart';

/// «سجل التعديلات والتعارضات» — كل تغيير مالي يُعرض هنا، ولا يُحذف شيء بصمت.
class ActivityScreen extends StatefulWidget {
  const ActivityScreen({super.key, required this.service});

  final DatabaseService service;

  @override
  State<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends State<ActivityScreen> {
  static const ActivityRepository _repo = ActivityRepository();

  List<ActivityEntry> _entries = const <ActivityEntry>[];
  List<ConflictEntry> _conflicts = const <ConflictEntry>[];
  ({int pending, int conflicts})? _summary;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final db = await widget.service.database;
      final entries = await _repo.recent(db, limit: 200);
      final conflicts = await _repo.conflicts(db);
      final summary = await _repo.summary(db);
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _conflicts = conflicts;
        _summary = summary;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'تعذّر قراءة السجل: $e';
        _loading = false;
      });
    }
  }

  String _when(DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final summary = _summary;
    return Scaffold(
      appBar: AppBar(
        title: const Text('سجل التعديلات'),
        actions: <Widget>[
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
            tooltip: 'تحديث',
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: <Widget>[
                if (_error != null)
                  Card(
                    color: theme.colorScheme.errorContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(_error!),
                    ),
                  ),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.history),
                    title: const Text('ملخّص'),
                    subtitle: Text(
                      summary == null
                          ? ''
                          : 'بانتظار الرفع: ${summary.pending} — '
                              'تعارضات موقوفة: ${summary.conflicts}',
                    ),
                  ),
                ),
                if (_conflicts.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 12),
                  Text('تعارضات تحتاج مراجعتك', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  for (final c in _conflicts)
                    Card(
                      color: theme.colorScheme.errorContainer,
                      child: ListTile(
                        leading: const Icon(Icons.report_problem_outlined),
                        title: Text(c.label),
                        subtitle: Text(
                          'الجهاز: ${c.deviceId}\nالنوع: ${c.opType}\nالوقت: ${c.hlc}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    'لم يُطبَّق أيّ من هذه التعديلات ولم يُحذف شيء. بياناتك كما هي، '
                    'والتعديل الموقوف محفوظ لمراجعته.',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 12),
                Text('كل التغييرات', style: theme.textTheme.titleMedium),
                const SizedBox(height: 6),
                if (_entries.isEmpty)
                  const Card(
                    child: ListTile(
                      leading: Icon(Icons.inbox_outlined),
                      title: Text('لا توجد تغييرات مسجّلة بعد'),
                      subtitle: Text('كل إضافة أو تعديل أو حذف سيظهر هنا مع وقته.'),
                    ),
                  ),
                for (final e in _entries)
                  Card(
                    child: ListTile(
                      leading: Icon(
                        e.needsAttention
                            ? Icons.report_outlined
                            : e.change == 'delete'
                                ? Icons.delete_outline
                                : e.change == 'update'
                                    ? Icons.edit_outlined
                                    : Icons.add_circle_outline,
                        color: e.needsAttention ? theme.colorScheme.error : null,
                      ),
                      title: Text(e.label),
                      subtitle: Text(
                        '${_when(e.at)}${e.deviceId == null ? '' : ' — جهاز ${e.deviceId}'}',
                        style: theme.textTheme.bodySmall,
                      ),
                      trailing: Text(
                        e.entityKey,
                        style: theme.textTheme.bodySmall,
                        textDirection: TextDirection.ltr,
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
