import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() => runApp(const XArtContactsApp());

class XArtContactsApp extends StatelessWidget {
  const XArtContactsApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'xArt Contacts',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          useMaterial3: true,
          scaffoldBackgroundColor: const Color(0xFF080D18),
          colorScheme: const ColorScheme.dark(
            primary: Color(0xFF55B9FF),
            secondary: Color(0xFF9B68FF),
            surface: Color(0xFF141D30),
          ),
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: const Color(0xFF141D30),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        home: const HomePage(),
      );
}

class ContactsBridge {
  static const _channel = MethodChannel('com.xart.contacts/native');
  static Future<bool> permissions() async =>
      await _channel.invokeMethod<bool>('requestPermissions') ?? false;

  static Future<Map<String, dynamic>> create({
    required String phone,
    required String name,
    required int count,
    required String batchId,
    required void Function(Map<String, dynamic>) onProgress,
  }) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'creationProgress' && call.arguments is Map) {
        onProgress(Map<String, dynamic>.from(call.arguments as Map));
      }
    });
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'createContacts',
        {
          'startPhone': phone,
          'baseName': name,
          'count': count,
          'batchId': batchId,
        },
      );
      return result ?? <String, dynamic>{};
    } finally {
      _channel.setMethodCallHandler(null);
    }
  }

  static Future<bool> stop() async =>
      await _channel.invokeMethod<bool>('stopCreation') ?? false;

  static Future<int> deleteCreated() async =>
      await _channel.invokeMethod<int>('deleteCreated') ?? 0;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _blue = Color(0xFF55B9FF);
  static const _maxCount = 500;

  final _phone = TextEditingController();
  final _name = TextEditingController();
  final _count = TextEditingController(text: '100');

  bool _busy = false;
  bool _stopping = false;
  int _created = 0;
  int _skipped = 0;
  int _failed = 0;
  int _processed = 0;
  int _total = 0;
  double _rate = 0;
  String _status = 'آماده ساخت مخاطبین';
  String _batchId = '';

  @override
  void initState() {
    super.initState();
    _phone.addListener(_refreshPreview);
    _name.addListener(_refreshPreview);
    _count.addListener(_refreshPreview);
  }

  void _refreshPreview() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _phone.removeListener(_refreshPreview);
    _name.removeListener(_refreshPreview);
    _count.removeListener(_refreshPreview);
    _phone.dispose();
    _name.dispose();
    _count.dispose();
    super.dispose();
  }

  String _generatedName(String base, int index) {
    final trimmed = base.trim();
    if (trimmed.isEmpty) return 'xArt Contact ${index + 1}';
    return index == 0 ? trimmed : '$trimmed ${index + 1}';
  }

  int? get _start => int.tryParse(_phone.text.trim());
  int? get _amount => int.tryParse(_count.text.trim());

  String _previewPhone(int index) {
    final raw = _phone.text.trim();
    final value = _start;
    if (value == null || !RegExp(r'^\d{7,15}$').hasMatch(raw)) return '—';
    return (value + index).toString().padLeft(raw.length, '0');
  }

  void _notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _create() async {
    final phone = _phone.text.trim();
    final name = _name.text.trim();
    final count = _amount;

    if (!RegExp(r'^\d{7,15}$').hasMatch(phone)) {
      _notify('شماره شروع باید ۷ تا ۱۵ رقم باشد.');
      return;
    }
    if (name.length > 60) {
      _notify('نام پایه حداکثر می‌تواند ۶۰ نویسه باشد.');
      return;
    }
    if (count == null || count < 1 || count > _maxCount) {
      _notify('تعداد باید بین ۱ تا $_maxCount باشد.');
      return;
    }
    final start = int.parse(phone);
    final max = int.parse('9' * phone.length);
    if (start + count - 1 > max) {
      _notify('شماره‌های تولیدشده از طول شماره شروع بیشتر می‌شوند.');
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تأیید ساخت'),
        content: Text(
          '$count مخاطب با شماره‌های متوالی بررسی و ثبت می‌شوند. '
          'شماره‌هایی که از قبل در دفترچه تلفن هستند رد خواهند شد. '
          'از شماره‌هایی استفاده کنید که متعلق به شما هستند یا مجوز ثبت آن‌ها را دارید.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('ادامه'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _stopping = false;
      _created = _skipped = _failed = _processed = 0;
      _total = count;
      _rate = 0;
      _status = 'در حال بررسی و ثبت مخاطبین…';
    });

    try {
      if (!await ContactsBridge.permissions()) {
        throw PlatformException(
          code: 'permission',
          message: 'مجوز مخاطبین داده نشد.',
        );
      }
      _batchId = 'xart_${DateTime.now().microsecondsSinceEpoch}';
      final result = await ContactsBridge.create(
        phone: phone,
        name: name,
        count: count,
        batchId: _batchId,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() {
            _created = (progress['created'] as num?)?.toInt() ?? _created;
            _skipped = (progress['skipped'] as num?)?.toInt() ?? _skipped;
            _processed = (progress['processed'] as num?)?.toInt() ?? _processed;
            _failed = (progress['failed'] as num?)?.toInt() ?? _failed;
            _rate = (progress['rate'] as num?)?.toDouble() ?? _rate;
            _status = _stopping ? 'در حال توقف امن…' : 'در حال ثبت مخاطبین…';
          });
        },
      );

      if (!mounted) return;
      setState(() {
        _created = (result['created'] as num?)?.toInt() ?? _created;
        _skipped = (result['skipped'] as num?)?.toInt() ?? _skipped;
        _failed = (result['failed'] as num?)?.toInt() ?? _failed;
        _processed = (result['processed'] as num?)?.toInt() ?? _processed;
        _rate = (result['rate'] as num?)?.toDouble() ?? _rate;
        final stopped = result['stopped'] == true;
        final error = result['error']?.toString();
        _status = stopped
            ? 'عملیات با درخواست شما متوقف شد'
            : (error != null && error.isNotEmpty
                ? 'عملیات با خطا متوقف شد'
                : 'عملیات به پایان رسید');
      });
      _notify('ثبت: $_created | تکراری: $_skipped | ناموفق: $_failed');
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _status = 'عملیات کامل نشد');
        _notify(e.message ?? 'خطا در دسترسی به مخاطبین');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'عملیات کامل نشد');
        _notify('خطا: $e');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _stopping = false;
        });
      }
    }
  }

  Future<void> _stop() async {
    if (!_busy || _stopping) return;
    setState(() {
      _stopping = true;
      _status = 'درخواست توقف ارسال شد…';
    });
    await ContactsBridge.stop();
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حذف مخاطبین xArt'),
        content: const Text(
          'فقط مخاطبینی حذف می‌شوند که نشان داخلی xArt Contacts را داشته باشند. '
          'پیشنهاد می‌شود پیش از حذف، از مخاطبین مهم پشتیبان بگیرید.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB94B59)),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _status = 'در حال شناسایی مخاطبین ساخته‌شده…';
    });
    try {
      if (!await ContactsBridge.permissions()) {
        throw PlatformException(code: 'permission', message: 'مجوز مخاطبین داده نشد.');
      }
      final deleted = await ContactsBridge.deleteCreated();
      if (mounted) {
        setState(() => _status = '$deleted مخاطب حذف شد');
        _notify('$deleted مخاطب xArt حذف شد.');
      }
    } on PlatformException catch (e) {
      if (mounted) _notify(e.message ?? 'حذف مخاطبین انجام نشد');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(String label, TextEditingController controller,
      {TextInputType type = TextInputType.text, String? hint}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        TextField(
          controller: controller,
          enabled: !_busy,
          keyboardType: type,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.left,
          decoration: InputDecoration(hintText: hint),
        ),
      ],
    );
  }

  Widget _stat(String label, int value, Color color) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF141D30),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Column(
            children: [
              Text('$value', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color)),
              const SizedBox(height: 4),
              Text(label, style: const TextStyle(fontSize: 11, color: Colors.white60)),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final amount = _amount;
    final previewCount = amount != null && amount > 0 ? amount : 0;
    final lastIndex = previewCount > 1 ? previewCount - 1 : 0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('xArt Contacts', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xFF173B60),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  child: Text('3.0.1', style: TextStyle(color: _blue, fontWeight: FontWeight.bold)),
                ),
              ),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 30),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF123A66), Color(0xFF191B3C)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: const Color(0xFF31577E)),
            ),
            child: const Row(
              children: [
                Icon(Icons.contacts_rounded, color: Colors.white, size: 38),
                SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Contact Generator', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                      SizedBox(height: 4),
                      Text('مدیریت و ثبت مخاطبین در دستگاه', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          const Text('اطلاعات ساخت', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 15),
          _field('شماره شروع', _phone, type: TextInputType.phone, hint: 'مثلاً 09302123080'),
          const SizedBox(height: 15),
          _field('نام پایه (اختیاری)', _name, hint: 'خالی بگذارید تا نام خودکار ساخته شود'),
          const SizedBox(height: 15),
          _field('تعداد مخاطبین (حداکثر $_maxCount)', _count, type: TextInputType.number),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF141D30),
              borderRadius: BorderRadius.circular(17),
              border: Border.all(color: const Color(0xFF293955)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('پیش‌نمایش شماره‌ها', style: TextStyle(color: Colors.white60, fontSize: 12)),
                const SizedBox(height: 12),
                for (final index in <int>[0, 1, 2].where((i) => previewCount > i))
                  _previewRow(index),
                if (previewCount > 4) ...[
                  const Divider(color: Color(0xFF293955)),
                  const Center(child: Text('…', style: TextStyle(color: Colors.white54))),
                  _previewRow(lastIndex),
                ],
                if (previewCount == 0)
                  const Text('پس از واردکردن شماره و تعداد، پیش‌نمایش نمایش داده می‌شود.',
                      style: TextStyle(color: Colors.white54, fontSize: 12)),
              ],
            ),
          ),
          const SizedBox(height: 18),
          if (_busy) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: LinearProgressIndicator(
                minHeight: 7,
                value: _total > 0 ? (_processed / _total).clamp(0.0, 1.0).toDouble() : null,
              ),
            ),
            const SizedBox(height: 10),
            Text('پیشرفت: $_processed از $_total', textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 12),
          ],
          if (_busy)
            SizedBox(
              height: 52,
              child: OutlinedButton.icon(
                onPressed: _stopping ? null : _stop,
                icon: const Icon(Icons.stop_circle_outlined),
                label: Text(_stopping ? 'در حال توقف…' : 'توقف امن عملیات'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFFFA0AA),
                  side: const BorderSide(color: Color(0xFF82404B)),
                ),
              ),
            )
          else
            SizedBox(
              height: 54,
              child: FilledButton.icon(
                onPressed: _create,
                icon: const Icon(Icons.bolt_rounded),
                label: const Text('شروع ساخت مخاطبین', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
          const SizedBox(height: 11),
          OutlinedButton.icon(
            onPressed: _busy ? null : _delete,
            icon: const Icon(Icons.delete_sweep_outlined),
            label: const Text('حذف مخاطبین ساخته‌شده توسط xArt'),
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFFFF9AA5),
              side: const BorderSide(color: Color(0xFF6D3540)),
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              _stat('ثبت‌شده', _created, _blue),
              const SizedBox(width: 8),
              _stat('تکراری', _skipped, const Color(0xFFFFC46B)),
              const SizedBox(width: 8),
              _stat('ناموفق', _failed, const Color(0xFFFF8B96)),
            ],
          ),
          const SizedBox(height: 13),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF101827),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              children: [
                Text(_status, textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 6),
                Text('سرعت ثبت: ${_rate.toStringAsFixed(1)} مخاطب در ثانیه',
                    style: const TextStyle(color: _blue, fontSize: 12, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
          const SizedBox(height: 22),
          const Center(
            child: Text('ابزار آفلاین xArt | پشتیبانی: @idofss',
                style: TextStyle(color: Colors.white38, fontSize: 11)),
          ),
        ],
      ),
    );
  }

  Widget _previewRow(int index) => Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: Row(
          children: [
            const Icon(Icons.person_outline, color: _blue, size: 18),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                _generatedName(_name.text, index),
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
            ),
            Text(_previewPhone(index),
                style: const TextStyle(color: Colors.white54, fontSize: 11)),
          ],
        ),
      );
}
