import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sotto/ui/app_controller.dart';
import 'package:sotto/ui/sotto_app.dart';

void main() {
  testWidgets('Onboarding creates identity and navigates to Home', (tester) async {
    final tmpDir = Directory.systemTemp.createTempSync('sotto_ui_test_');
    addTearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    final ctrl = AppController.create(baseDir: tmpDir, autoStartNetwork: false);
    await tester.pumpWidget(SottoApp(ctrl: ctrl));

    expect(find.text('Sotto Messenger'), findsOneWidget);
    final createBtn = find.text('Create Post-Quantum Identity');
    expect(createBtn, findsOneWidget);

    await tester.ensureVisible(createBtn);
    await tester.pumpAndSettle();
    await tester.tap(createBtn);
    await tester.pumpAndSettle();

    expect(ctrl.store.hasIdentity, isTrue);
    expect(find.text('Sotto'), findsOneWidget);
    expect(find.text('Saved Notes'), findsAtLeastNWidgets(1));
    ctrl.dispose();
  });
}
