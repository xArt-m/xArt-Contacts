import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/bridge.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import '../ui/widgets.dart';

const String kVersion = '4.4.0';
const int kBuildNo = 9;

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  Widget _sw(String title, String? sub, bool v, ValueChanged<bool> f) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: v,
        onChanged: f,
        title: Text(title, style: const TextStyle(fontSize: 14)),
        subtitle: sub == null ? null : Text(sub, style: const TextStyle(color: C.text2, fontSize: 12)),
        activeColor: C.cyan,
      );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) => PageScaffold(
        title: 'nav_settings'.tr,
        children: [
          Glass(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('theme'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 12),
              Wrap(spacing: 12, runSpacing: 12, children: [
                for (var i = 0; i < ThemeCfg.all.length; i++)
                  Pressable(
                    onTap: () => app.setTheme(i),
                    child: Column(children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 240),
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [ThemeCfg.all[i].a2, ThemeCfg.all[i].a1, ThemeCfg.all[i].a3]),
                          border: Border.all(color: app.themeIdx == i ? Colors.white : Colors.white.o(0.2), width: app.themeIdx == i ? 3 : 1),
                        ),
                        child: app.themeIdx == i ? Icon(Icons.check_rounded, color: ThemeCfg.all[i].onAccent) : null,
                      ),
                      const SizedBox(height: 4),
                      Text(ThemeCfg.all[i].name, style: TextStyle(fontSize: 10.5, color: app.themeIdx == i ? Colors.white : C.text2)),
                    ]),
                  ),
              ]),
              const SizedBox(height: 18),
              Row(children: [
                Expanded(child: Text('glass'.tr, style: const TextStyle(fontWeight: FontWeight.w800))),
                Text('${(app.glass * 100).round()}%', style: TextStyle(color: C.cyan, fontWeight: FontWeight.w800)),
              ]),
              Text('glass_sub'.tr, style: const TextStyle(color: C.text2, fontSize: 11.5)),
              Slider(value: app.glass, min: 0, max: 1, divisions: 100, activeColor: C.cyan, onChanged: (v) => app.setGlass(v)),
              _sw('lite_mode'.tr, 'lite_sub'.tr, app.lite, (v) => app.setFlag('lite', v)),
              _sw('haptics'.tr, null, app.haptics, (v) => app.setFlag('haptics', v)),
              _sw('confirm_create_setting'.tr, null, app.confirmCreate, (v) => app.setFlag('confirmCreate', v)),
              _sw('ultra_fast'.tr, 'ultra_fast_sub'.tr, app.ultraFast, (v) => app.setFlag('ultraFast', v)),
              const SizedBox(height: 8),
              Text('language'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 10),
              Wrap(spacing: 8, children: [
                ChipX(label: 'فارسی', selected: app.lang == 'fa', onTap: () => app.setLang('fa')),
                ChipX(label: 'English', selected: app.lang == 'en', onTap: () => app.setLang('en')),
                ChipX(label: 'العربية', selected: app.lang == 'ar', onTap: () => app.setLang('ar')),
              ]),
            ]),
          ),
          SectionTitle('performance'.tr),
          const _PerfCard(),
          SectionTitle('privacy'.tr),
          Glass(child: Text('privacy_text'.tr, style: const TextStyle(color: C.text2, height: 1.6, fontSize: 12.5))),
          SectionTitle('about'.tr),
          Glass(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                ClipRRect(borderRadius: BorderRadius.circular(14), child: Image.asset('assets/icon/logo.png', width: 52, height: 52)),
                const SizedBox(width: 12),
                const Expanded(child: Text('xArt Contacts', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900))),
                const Pill('$kVersion ($kBuildNo)'),
              ]),
              const SizedBox(height: 10),
              Text('about_text'.tr, style: const TextStyle(color: C.text2, height: 1.6, fontSize: 12.5)),
              const SizedBox(height: 12),
              GlassButton(label: 'support_btn'.tr, icon: Icons.support_agent_rounded, color: C.blue, onPressed: Bridge.openSupport),
            ]),
          ),
        ],
      ),
    );
  }
}

/// Engine performance: last on-device benchmark result + run button.
/// The benchmark itself (create -> verify -> delete -> verify) is real and
/// lives in widgets.showBenchmarkDialog; this card only displays/stores nothing.
class _PerfCard extends StatefulWidget {
  const _PerfCard();
  @override
  State<_PerfCard> createState() => _PerfCardState();
}

class _PerfCardState extends State<_PerfCard> {
  String? _summary;
  int _when = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _summary = p.getString('bench_summary');
        _when = p.getInt('bench_when') ?? 0;
      });
    } catch (_) {}
  }

  String _fmtWhen(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) => Glass(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(Icons.speed_rounded, color: C.cyan),
            const SizedBox(width: 10),
            Expanded(child: Text('last_benchmark'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5))),
          ]),
          const SizedBox(height: 8),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Text(_summary ?? 'no_benchmark'.tr, style: const TextStyle(color: C.text2, fontSize: 12.5, height: 1.5)),
          ),
          if (_when > 0) Text(_fmtWhen(_when), style: const TextStyle(color: C.text2, fontSize: 11.5)),
          const SizedBox(height: 6),
          Text('perf_hint'.tr, style: const TextStyle(color: C.text2, fontSize: 12, height: 1.5)),
          const SizedBox(height: 12),
          GlassButton(
            label: 'bench_run'.tr,
            icon: Icons.play_arrow_rounded,
            color: C.cyan,
            onPressed: () async {
              await showBenchmarkDialog(context, initialPhone: app.lastPhone);
              _load();
            },
          ),
        ]),
      );
}
