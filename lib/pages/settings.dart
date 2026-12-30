import 'package:flutter/material.dart';
import '../core/bridge.dart';
import '../core/i18n.dart';
import '../core/state.dart';
import '../core/theme.dart';
import '../ui/widgets.dart';
import 'history.dart';

const String kVersion = '4.2.0';
const int kBuildNo = 6;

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
              const SizedBox(height: 8),
              Text('batch_size'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
              Text('batch_size_sub'.tr, style: const TextStyle(color: C.text2, fontSize: 11.5)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                for (final n in const [50, 100, 200, 400]) ChipX(label: '$n', selected: app.batchSize == n, onTap: () => app.setBatchSize(n)),
              ]),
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
          SectionTitle('privacy'.tr),
          Glass(child: Text('privacy_text'.tr, style: const TextStyle(color: C.text2, height: 1.6, fontSize: 12.5))),
          SectionTitle('history_title'.tr),
          Glass(
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const HistoryPage())),
            child: Row(children: [
              Container(width: 42, height: 42, decoration: BoxDecoration(color: C.cyan.o(0.12), shape: BoxShape.circle), child: Icon(Icons.history_rounded, color: C.cyan)),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('history_title'.tr, style: const TextStyle(fontWeight: FontWeight.w800)), Text('history_sub'.tr, style: const TextStyle(color: C.text2, fontSize: 12))])),
              ValueListenableBuilder<List<OperationRecord>>(valueListenable: app.history, builder: (context, items, _) => Text('${items.length}', style: TextStyle(color: C.cyan, fontWeight: FontWeight.w900))),
              const SizedBox(width: 6),
              Icon(L10n.rtl ? Icons.chevron_left_rounded : Icons.chevron_right_rounded, color: C.text2),
            ]),
          ),
          SectionTitle('about'.tr),
          Glass(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                ClipRRect(borderRadius: BorderRadius.circular(14), child: Image.asset('assets/icon/logo.png', width: 52, height: 52)),
                const SizedBox(width: 12),
                const Expanded(child: Text('X.Art Contacts', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900))),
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
