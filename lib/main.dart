import 'dart:io';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'ui/app_controller.dart';
import 'ui/sotto_app.dart';

Future<Directory?> _resolveVaultDir() async {
  if (!Platform.isAndroid) return null;
  try {
    const channel = MethodChannel('ir.sotto.messenger/paths');
    final filesDir = await channel.invokeMethod<String>('getFilesDir');
    if (filesDir != null && filesDir.isNotEmpty) {
      return Directory('$filesDir/sotto_vault');
    }
  } catch (_) {}
  return null;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final baseDir = await _resolveVaultDir();
  final controller = AppController.create(baseDir: baseDir);
  runApp(SottoApp(ctrl: controller));
}
