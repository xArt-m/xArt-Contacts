import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'core/i18n.dart';
import 'core/state.dart';
import 'core/theme.dart';
import 'pages/create.dart';
import 'ui/capsule.dart';
import 'ui/splash.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(statusBarColor: Colors.transparent, systemNavigationBarColor: Colors.transparent, statusBarIconBrightness: Brightness.light, systemNavigationBarIconBrightness: Brightness.light));
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const XArtContactsApp());
}

class XArtContactsApp extends StatefulWidget {
  const XArtContactsApp({super.key});
  @override
  State<XArtContactsApp> createState() => _XArtContactsAppState();
}

class _XArtContactsAppState extends State<XArtContactsApp> {
  final Future<void> _boot = app.boot();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: ThemeCfg.index,
      builder: (context, themeI, _) => ValueListenableBuilder<String>(
        valueListenable: app.langN,
        builder: (context, lang, _) => MaterialApp(
          key: ValueKey('app-$lang-$themeI'),
          title: 'X.Art Contacts',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(),
          locale: Locale(lang),
          supportedLocales: const [Locale('fa'), Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (context, child) => Directionality(textDirection: L10n.rtl ? TextDirection.rtl : TextDirection.ltr, child: child ?? const SizedBox.shrink()),
          home: FutureBuilder<void>(
            future: _boot,
            builder: (context, snap) => Stack(children: [
              if (snap.connectionState == ConnectionState.done) const Shell() else const Scaffold(body: AuroraBackground()),
              const _SplashHost(),
            ]),
          ),
        ),
      ),
    );
  }
}

class _SplashHost extends StatefulWidget {
  const _SplashHost();
  @override
  State<_SplashHost> createState() => _SplashHostState();
}

class _SplashHostState extends State<_SplashHost> {
  static bool _shown = false;
  bool done = _shown;
  @override
  Widget build(BuildContext context) {
    if (done) return const SizedBox.shrink();
    return Positioned.fill(
      child: SplashOverlay(onDone: () {
        _shown = true;
        if (mounted) setState(() => done = true);
      }),
    );
  }
}

class Shell extends StatelessWidget {
  const Shell({super.key});

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Scaffold(
      body: Stack(children: [
        const Positioned.fill(child: AuroraBackground()),
        const CreatePage(),
        Positioned(top: top > 14 ? top - 8 : 4, left: 0, right: 0, child: const Center(child: OpCapsule())),
      ]),
    );
  }
}
