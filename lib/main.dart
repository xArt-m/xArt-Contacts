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
          scaffoldBackgroundColor: const Color(0xFF090D14),
          colorScheme: const ColorScheme.dark(
            primary: Color(0xFF73A7FF),
            secondary: Color(0xFF73A7FF),
            surface: Color(0xFF141C29),
          ),
          useMaterial3: true,
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: const Color(0xFF141C29),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFF253247))),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFF73A7FF))),
          ),
        ),
        home: const HomePage(),
      );
}

class ContactsBridge {
  static const _channel = MethodChannel('com.xart.contacts/native');
  static Future<bool> permissions() async => await _channel.invokeMethod<bool>('requestPermissions') ?? false;
  static Future<int> create(List<Map<String, String>> contacts, String batchId) async =>
      await _channel.invokeMethod<int>('createContacts', {'contacts': contacts, 'batchId': batchId}) ?? 0;
  static Future<int> deleteCreated() async => await _channel.invokeMethod<int>('deleteCreated') ?? 0;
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
  int _tab = 0;
  bool _busy = false;
  String _status = 'آماده ساخت مخاطبین';
  int _lastCreated = 0;
  static const _blue = Color(0xFF73A7FF);

  @override
  void initState() {
    super.initState();
    _phone.addListener(_refreshPreview);
    _name.addListener(_refreshPreview);
  }

  void _refreshPreview() { if (mounted) setState(() {}); }

  @override
  void dispose() { _phone.dispose(); _name.dispose(); _count.dispose(); super.dispose(); }

  String _generatedName(String base, int index) => index == 0 ? base : '$base$index';
  String _generatedPhone(String base, int index) => (int.parse(base) + index).toString().padLeft(base.length, '0');

  Future<void> _create() async {
    final phone = _phone.text.trim();
    final name = _name.text.trim();
    final count = int.tryParse(_count.text.trim());
    if (!RegExp(r'^\d{7,15}$').hasMatch(phone)) { _message('شماره باید فقط شامل ۷ تا ۱۵ رقم باشد.'); return; }
    if (name.isEmpty || name.length > 60) { _message('نام مخاطب را درست وارد کنید.'); return; }
    if (count == null || count < 1 || count > 10000) { _message('تعداد باید بین ۱ تا ۱۰٬۰۰۰ باشد.'); return; }
    if (int.parse(phone) + count - 1 > int.parse('9' * phone.length)) { _message('با این تعداد، طول شماره از حد مجاز بیشتر می‌شود.'); return; }
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('تأیید ساخت مخاطبین'),
      content: Text('تعداد $count مخاطب با شماره‌های متوالی در دفترچه تلفن ذخیره می‌شود. ادامه می‌دهید؟'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('انصراف')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('شروع'))],
    ));
    if (confirmed != true || !mounted) return;
    setState(() { _busy = true; _status = 'در حال آماده‌سازی...'; });
    try {
      if (!await ContactsBridge.permissions()) throw PlatformException(code: 'permission', message: 'مجوز مخاطبین داده نشد.');
      final batchId = 'xart_${DateTime.now().microsecondsSinceEpoch}';
      // Keep each platform-channel payload bounded; Android writes in provider batches.
      var created = 0;
      for (var start = 0; start < count; start += 250) {
        final end = (start + 250 < count) ? start + 250 : count;
        final chunk = List.generate(end - start, (i) {
          final index = start + i;
          return {'name': _generatedName(name, index), 'phone': _generatedPhone(phone, index)};
        });
        created += await ContactsBridge.create(chunk, batchId);
        if (mounted) setState(() => _status = 'ذخیره مخاطبین: $created از $count');
      }
      if (!mounted) return;
      setState(() { _lastCreated = created; _status = '$created مخاطب با موفقیت ساخته شد'; });
      _message('$created مخاطب به دفترچه تلفن اضافه شد.');
    } on PlatformException catch (e) {
      if (mounted) { setState(() => _status = 'عملیات کامل نشد'); _message(e.message ?? 'خطا در دسترسی به مخاطبین'); }
    } catch (e) {
      if (mounted) { setState(() => _status = 'عملیات کامل نشد'); _message('خطا: $e'); }
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('حذف مخاطبین ساخته‌شده'),
      content: const Text('فقط مخاطبینی حذف می‌شوند که توسط xArt Contacts ثبت شده‌اند. مخاطبین شخصی شما دست‌نخورده می‌مانند. ادامه می‌دهید؟'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('انصراف')), FilledButton(style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB94B59)), onPressed: () => Navigator.pop(context, true), child: const Text('حذف'))],
    ));
    if (confirmed != true || !mounted) return;
    setState(() { _busy = true; _status = 'در حال شناسایی مخاطبین ساخته‌شده...'; });
    try {
      if (!await ContactsBridge.permissions()) throw PlatformException(code: 'permission', message: 'مجوز مخاطبین داده نشد.');
      final deleted = await ContactsBridge.deleteCreated();
      if (mounted) { setState(() => _status = '$deleted مخاطب حذف شد'); _message('$deleted مخاطب ساخته‌شده حذف شد.'); }
    } on PlatformException catch (e) { if (mounted) _message(e.message ?? 'حذف مخاطبین انجام نشد'); }
    finally { if (mounted) setState(() => _busy = false); }
  }

  void _message(String value) { if (!mounted) return; ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value), behavior: SnackBarBehavior.floating)); }

  Widget _field(String label, TextEditingController controller, {TextInputType type = TextInputType.text, String? hint}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [Text(label, style: const TextStyle(fontWeight: FontWeight.w600)), const SizedBox(height: 9), TextField(controller: controller, keyboardType: type, textDirection: TextDirection.ltr, textAlign: TextAlign.left, decoration: InputDecoration(hintText: hint))]);

  Widget _home() => ListView(padding: const EdgeInsets.fromLTRB(20, 24, 20, 110), children: [
    Row(children: [Container(width: 48, height: 48, decoration: BoxDecoration(color: _blue.withOpacity(.14), borderRadius: BorderRadius.circular(15)), child: const Icon(Icons.contacts_rounded, color: _blue, size: 27)), const SizedBox(width: 12), const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('xArt Contacts', style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold)), Text('مدیریت سریع مخاطبین', style: TextStyle(color: Colors.white54, fontSize: 12))])]),
    const SizedBox(height: 28),
    const Text('ساخت گروهی مخاطبین', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
    const SizedBox(height: 7), const Text('شماره و نام پایه را وارد کنید؛ باقی مخاطبین خودکار ساخته می‌شوند.', style: TextStyle(color: Colors.white60, height: 1.7)),
    const SizedBox(height: 22), _field('شماره شروع', _phone, type: TextInputType.phone, hint: 'مثلاً 09302123080'),
    const SizedBox(height: 17), _field('نام پایه مخاطب', _name, hint: 'مثلاً x'),
    const SizedBox(height: 17), _field('تعداد مخاطبین', _count, type: TextInputType.number, hint: 'حداکثر 10000'),
    const SizedBox(height: 18), Container(padding: const EdgeInsets.all(15), decoration: BoxDecoration(color: const Color(0xFF141C29), borderRadius: BorderRadius.circular(16), border: Border.all(color: const Color(0xFF253247))), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('پیش‌نمایش', style: TextStyle(color: Colors.white60, fontSize: 12)), const SizedBox(height: 12), for (var i = 0; i < 4; i++) Padding(padding: const EdgeInsets.only(bottom: 9), child: Row(children: [const Icon(Icons.person_outline, color: _blue, size: 19), const SizedBox(width: 10), Expanded(child: Text(_generatedName(_name.text.isEmpty ? 'x' : _name.text, i), style: const TextStyle(fontWeight: FontWeight.w600))), Text(_previewPhone(i), style: const TextStyle(color: Colors.white54, fontSize: 12))]))])),
    const SizedBox(height: 20), SizedBox(height: 54, child: FilledButton.icon(onPressed: _busy ? null : _create, icon: const Icon(Icons.bolt_rounded), label: const Text('ساخت مخاطبین', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)))),
    const SizedBox(height: 12), SizedBox(height: 50, child: OutlinedButton.icon(onPressed: _busy ? null : _delete, icon: const Icon(Icons.delete_sweep_outlined), label: const Text('حذف مخاطبین ساخته‌شده'), style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFFF8B96), side: const BorderSide(color: Color(0xFF6D3540))))),
    const SizedBox(height: 20), if (_busy) const LinearProgressIndicator(), Text(_status, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60, fontSize: 12)),
    if (_lastCreated > 0) Padding(padding: const EdgeInsets.only(top: 8), child: Text('آخرین ساخت: $_lastCreated مخاطب', textAlign: TextAlign.center, style: const TextStyle(color: _blue, fontSize: 12))),
  ]);

  String _previewPhone(int i) { final value = int.tryParse(_phone.text.trim()); if (value == null || _phone.text.trim().isEmpty) return '—'; return (value + i).toString().padLeft(_phone.text.trim().length, '0'); }

  Widget _about() => Center(child: Padding(padding: const EdgeInsets.all(28), child: Column(mainAxisSize: MainAxisSize.min, children: [Container(width: 76, height: 76, decoration: BoxDecoration(color: _blue.withOpacity(.13), borderRadius: BorderRadius.circular(24)), child: const Icon(Icons.contacts_rounded, color: _blue, size: 40)), const SizedBox(height: 18), const Text('xArt Contacts', style: TextStyle(fontSize: 23, fontWeight: FontWeight.bold)), const SizedBox(height: 5), const Text('نسخه 1.0.0', style: TextStyle(color: Colors.white54)), const SizedBox(height: 20), const Text('ابزار آفلاین ساخت و مدیریت گروهی مخاطبین گوشی.', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, height: 1.8)), const SizedBox(height: 28), SizedBox(width: double.infinity, height: 50, child: OutlinedButton.icon(onPressed: () => launchSupport(), icon: const Icon(Icons.telegram), label: const Text('ارتباط با پشتیبانی @idofss')))])));

  Future<void> launchSupport() async { await const MethodChannel('com.xart.contacts/native').invokeMethod('openSupport'); }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('xArt Contacts', style: TextStyle(fontWeight: FontWeight.bold)), backgroundColor: Colors.transparent),
    body: SafeArea(child: _tab == 0 ? _home() : _about()),
    bottomNavigationBar: NavigationBar(backgroundColor: const Color(0xFF111824), indicatorColor: _blue.withOpacity(.17), selectedIndex: _tab, onDestinationSelected: (v) => setState(() => _tab = v), destinations: const [NavigationDestination(icon: Icon(Icons.contacts_outlined), selectedIcon: Icon(Icons.contacts), label: 'مخاطبین'), NavigationDestination(icon: Icon(Icons.info_outline), selectedIcon: Icon(Icons.info), label: 'درباره')]),
  );
}
