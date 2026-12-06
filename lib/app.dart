import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'core/theme.dart';
import 'data/app_store.dart';
import 'ui/home_page.dart';

class WebDavPlayerApp extends StatelessWidget {
  const WebDavPlayerApp({super.key, required this.store});

  final AppStore store;

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: MaterialApp(
        title: '4K WebDAV 播放器',
        debugShowCheckedModeBanner: false,
        theme: buildDarkTheme(),
        home: const HomePage(),
      ),
    );
  }
}
