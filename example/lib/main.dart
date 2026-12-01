import 'dart:async';

import 'package:ludyx_example/components.dart' as ludyx_components;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_ludyx/flutter_ludyx.dart';

final GlobalKey<NavigatorState> navigatorKey = .new();

const String _bundleUrl = String.fromEnvironment('LUDYX_BUNDLE_URL');

final LudyxBundleAssetConfig _assetConfig = .new(bundlePath: 'assets/lua');

final LudyxBundleRemoteConfig? _remoteConfig = _bundleUrl.isEmpty
    ? null
    : .new(
        baseUrl: _bundleUrl,
        publicKey: const String.fromEnvironment('LUDYX_PUBLIC_KEY'),
        aesKey: const String.fromEnvironment('LUDYX_AES_KEY'),
        authorization: const String.fromEnvironment('LUDYX_AUTHORIZATION'),
      );

Future<void> loadScripts() async {
  final remote = _remoteConfig;
  if (remote != null) {
    final ok = await LudyxBundleManager.syncAndLoad(config: remote);
    if (ok && LudyxBundleManager.loadedScripts.isNotEmpty) {
      return;
    }
  }
  await LudyxBundleManager.syncAndLoad(config: _assetConfig);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  ludyx_components.init();
  await loadScripts();

  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _remoteConfig != null) {
      loadScripts();
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ludyx Demo',
      theme: ThemeData(colorScheme: .fromSeed(seedColor: Colors.deepPurple)),
      navigatorKey: navigatorKey,
      routes: {
        '/home': (_) => BaseScreen(routeName: '/home'),
        '/detail': (_) => BaseScreen(routeName: '/detail'),
      },
      initialRoute: '/home',
    );
  }
}

class const BaseScreen({super.key, required final String routeName})
    extends StatefulWidget {
  @override
  State<BaseScreen> createState() => _BaseScreenState();
}

class _BaseScreenState extends State<BaseScreen> {
  late FlutterLudyx ludyx;
  late LudyxHelper _helper;
  late final ValueNotifier<Map<String, dynamic>> component;
  StreamSubscription<String>? _versions;

  @override
  void initState() {
    super.initState();
    component = .new({});
    _boot();
    _versions = LudyxBundleManager.versions.listen((_) {
      if (!mounted) {
        return;
      }
      _helper.dispose();
      _boot();
    });
  }

  void _boot() {
    ludyx = .new();
    _setupHelpers();
    ludyx.loadMain();
    _rebuild();
  }

  void _setupHelpers() {
    _helper = LudyxHelper(ludyx)
        .withModuleSearcher()
        .withLogger()
        .withNavigatorHelper(navigatorKey)
        .withHttpHelper(allowedHosts: {'jsonplaceholder.typicode.com'})
        .withFlutterHelper(_rebuild);
    _helper.setup();
  }

  void _rebuild() {
    component.value = ludyx.callFn('GetView', [widget.routeName]) ?? {};
  }

  @override
  void dispose() {
    _versions?.cancel();
    _helper.dispose();
    component.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ValueListenableBuilder<Map<String, dynamic>>(
        valueListenable: component,
        builder: (context, value, child) {
          if (value.isEmpty) {
            return SizedBox.shrink();
          }
          return SizedBox(width: .infinity, child: Components.build(value));
        },
      ),
    );
  }
}
