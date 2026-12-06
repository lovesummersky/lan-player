import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'app.dart';
import 'data/app_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // libmpv 必须先初始化，否则 VideoController 会直接崩
  MediaKit.ensureInitialized();

  final store = AppStore();
  await store.load();

  runApp(WebDavPlayerApp(store: store));
}
