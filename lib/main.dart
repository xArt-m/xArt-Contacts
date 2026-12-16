import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() => runApp(const XArtContactsApp());

class XArtContactsApp extends StatelessWidget {
  const XArtContactsApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'xArt Contacts',
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: const Color(0xFF080D18),
          colorScheme: const ColorScheme.dark(
            primary: Color(0xFF55B9FF),
            secondary: Color(0xFF9B68FF),
            surface: Color(0xFF141D30),
          ),
          useMaterial3: true,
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
  }) async {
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
  }

  static Future<int> deleteCreated() async =>
      await _channel.invokeMethod<int>('deleteCreated') ?? 0;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _phone = TextEditingController(text: '09302123080');
  final _name = TextEditingController(text: 'x');
  final _count = TextEditingController(text: '10000');
  bool _busy = false;
  int _lastCreated = 0;
  String _status = 'آماده ساخت مخاطبین';
  static const _blue = Color(0xFF55B9FF);

  @override
  void initState() {
    super.initState();
    _phone.addListener(_refreshPreview);
    _name.addListener(_refreshPreview);
  }

  void _refreshPreview() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _phone.dispose();
    _name.dispose();
    _count.dispose();
    super.dispose();
  }

  String _generatedName(String base, int i) => i == 0 ? base : '$base$i';

  String _previewPhone(int i) {
    final value = int.tryParse(_phone.text.trim());
    if (value == null || _phone.text.trim().isEmpty) return '—';
    return (value + i).toString().padLeft(_phone.text.trim().length, '0');
  }

  void _message(String value) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(value), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _create() async {
    final phone = _phone.text.trim();
    final name = _name.text.trim();
    final count = int.tryParse(_count.text.trim());

    if (!RegExp(r'^\d{7,15}$').hasMatch(phone)) {
      _message('شماره باید فقط شامل ۷ تا ۱۵ رقم باشد.');
      return;
    }
    if (name.isEmpty || name.length > 60) {
      _message('نام مخاطب را درست وارد کنید.');
      return;
    }
    if (count == null || count < 1 || count > 10000) {
      _message('تعداد باید بین ۱ تا ۱۰٬۰۰۰ باشد.');
      return;
    }
    final start = int.parse(phone);
    final max = int.parse('9' * phone.length);
    if (start + count - 1 > max) {
      _message('با این تعداد، طول شماره از حد مجاز بیشتر می‌شود.');
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تأیید ساخت مخاطبین'),
        content: Text(
          '$count مخاطب با شماره‌های متوالی ساخته می‌شود. '
          'عملیات در دسته‌های داخلی اندروید انجام خواهد شد. ادامه می‌دهید؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('شروع'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _status = 'در حال ثبت مخاطبین در دیتابیس اندروید…';
    });

    try {
      if (!await ContactsBridge.permissions()) {
        throw PlatformException(
          code: 'permission',
          message: 'مجوز مخاطبین داده نشد.',
        );
      }
      final id = 'xart_${DateTime.now().microsecondsSinceEpoch}';
      final result = await ContactsBridge.create(
        phone: phone,
        name: name,
        count: count,
        batchId: id,
      );
      final created = (result['created'] as num?)?.toInt() ?? 0;
      final elapsedMs = (result['elapsedMs'] as num?)?.toInt() ?? 0;
      final requested = (result['requested'] as num?)?.toInt() ?? count;
      final rate = elapsedMs > 0 ? created * 1000 / elapsedMs : 0.0;

      if (!mounted) return;
      setState(() {
        _lastCreated = created;
        _status = 'ثبت: $created از $requested | زمان: ${(elapsedMs / 1000).toStringAsFixed(2)} ثانیه';
      });
      _message(
        '$created مخاطب ثبت شد | ${rate.toStringAsFixed(1)} مخاطب در ثانیه',
      );
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _status = 'عملیات کامل نشد');
        _message(e.message ?? 'خطا در دسترسی به مخاطبین');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'عملیات کامل نشد');
        _message('خطا: $e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حذف مخاطبین ساخته‌شده'),
        content: const Text(
          'فقط مخاطبینی که نشان اختصاصی xArt Contacts را دارند حذف می‌شوند. '
          'با این حال، قبل از اولین استفاده از حذف، از مخاطبین مهم خود پشتیبان بگیرید.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFB94B59),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _status = 'در حال شناسایی مخاطبین xArt…';
    });
    try {
      if (!await ContactsBridge.permissions()) {
        throw PlatformException(
          code: 'permission',
          message: 'مجوز مخاطبین داده نشد.',
        );
      }
      final deleted = await ContactsBridge.deleteCreated();
      if (mounted) {
        setState(() => _status = '$deleted مخاطب حذف شد');
        _message('$deleted مخاطب ساخته‌شده حذف شد.');
      }
    } on PlatformException catch (e) {
      if (mounted) _message(e.message ?? 'حذف مخاطبین انجام نشد');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(String label, TextEditingController controller,
      {TextInputType type = TextInputType.text}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        TextField(
          controller: controller,
          keyboardType: type,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.left,
          decoration: const InputDecoration(
            filled: true,
            fillColor: Color(0xFF141D30),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(14)),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('xArt Contacts',
            style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          Row(
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF087DFF), Color(0xFF923BFF)],
                  ),
                  borderRadius: BorderRadius.circular(17),
                ),
                child: const Icon(Icons.contact_phone_rounded,
                    color: Colors.white, size: 30),
              ),
              const SizedBox(width: 13),
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('xArt Contacts',
                      style:
                          TextStyle(fontSize: 21, fontWeight: FontWeight.bold)),
                  Text('نسخه 2.0.1',
                      style: TextStyle(color: Colors.white60, fontSize: 12)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 28),
          const Text('ساخت گروهی مخاطبین',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text(
            'نام و شماره شروع را وارد کنید؛ برنامه باقی مخاطبین را در اندروید ایجاد می‌کند.',
            style: TextStyle(color: Colors.white60, height: 1.7),
          ),
          const SizedBox(height: 20),
          _field('شماره شروع', _phone, type: TextInputType.phone),
          const SizedBox(height: 16),
          _field('نام پایه مخاطب', _name),
          const SizedBox(height: 16),
          _field('تعداد مخاطبین (حداکثر ۱۰٬۰۰۰)', _count,
              type: TextInputType.number),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(15),
            decoration: BoxDecoration(
              color: const Color(0xFF141D30),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFF293955)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('پیش‌نمایش',
                    style: TextStyle(color: Colors.white60, fontSize: 12)),
                const SizedBox(height: 12),
                for (var i = 0; i < 4; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 9),
                    child: Row(
                      children: [
                        const Icon(Icons.person_outline,
                            color: _blue, size: 19),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _generatedName(
                                _name.text.isEmpty ? 'x' : _name.text, i),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        Text(_previewPhone(i),
                            style: const TextStyle(
                                color: Colors.white54, fontSize: 12)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          SizedBox(
            height: 54,
            child: FilledButton.icon(
              onPressed: _busy ? null : _create,
              icon: const Icon(Icons.bolt_rounded),
              label: const Text('ساخت مخاطبین',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 50,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _delete,
              icon: const Icon(Icons.delete_sweep_outlined),
              label: const Text('حذف مخاطبین ساخته‌شده'),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFFF8B96),
                side: const BorderSide(color: Color(0xFF6D3540)),
              ),
            ),
          ),
          const SizedBox(height: 20),
          if (_busy) const LinearProgressIndicator(),
          const SizedBox(height: 9),
          Text(_status,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white60, fontSize: 12)),
          if (_lastCreated > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('آخرین ساخت: $_lastCreated مخاطب',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _blue, fontSize: 12)),
            ),
          const SizedBox(height: 30),
          const Center(
            child: Text('ابزار آفلاین xArt | پشتیبانی: @idofss',
                style: TextStyle(color: Colors.white38, fontSize: 11)),
          ),
        ],
      ),
    );
  }
}
