import 'package:material_ui/material_ui.dart';
import 'ui/app_controller.dart';
import 'ui/sotto_app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = AppController.create();
  runApp(SottoApp(ctrl: controller));
}
