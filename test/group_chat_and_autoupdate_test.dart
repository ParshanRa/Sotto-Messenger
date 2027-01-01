import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sotto/crypto/sha.dart';
import 'package:sotto/data/local_store.dart';
import 'package:sotto/net/app_updater.dart';
import 'package:sotto/ui/app_controller.dart';
import 'package:sotto/ui/screens/chat_screen.dart';
import 'package:sotto/ui/screens/contact_profile_screen.dart';
import 'package:sotto/ui/sotto_theme.dart';

void main() {
  group('Group Chat Rendering & Messaging (No Grey Screen)', () {
    testWidgets('Newly created empty group opens with header & composer and sends messages cleanly', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('sotto_grp_ui_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final ctrl = AppController.create(baseDir: tmp, autoStartNetwork: false);
      ctrl.completeOnboarding('Kasra');
      final grp = ctrl.store.createGroupWithMembers('Test Group', []);
      final pal = SottoThemes.get('light');

      await tester.pumpWidget(
        MaterialApp(
          theme: SottoThemes.buildThemeData(pal),
          home: Directionality(
            textDirection: TextDirection.ltr,
            child: ChatScreen(
              ctrl: ctrl,
              peerId: grp.id,
              onBack: () {},
              onOpenProfile: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Zero exceptions, header & empty-group prompt & composer MUST be rendered!
      expect(find.text('Test Group'), findsOneWidget);
      expect(find.textContaining('Group is ready'), findsOneWidget);
      final inputField = find.byType(TextField);
      expect(inputField, findsOneWidget);

      // Type and send a message inside the group -> MUST appear immediately without crashing!
      await tester.enterText(inputField, 'Hello group members!');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(ctrl.store.getMessages(grp.id).length, 1);
      expect(ctrl.store.getMessages(grp.id).first.body, 'Hello group members!');
      expect(find.text('Hello group members!'), findsOneWidget);

      // Group Info screen also renders cleanly without crashing
      await tester.pumpWidget(
        MaterialApp(
          theme: SottoThemes.buildThemeData(pal),
          home: Directionality(
            textDirection: TextDirection.ltr,
            child: ContactProfileScreen(
              ctrl: ctrl,
              peerId: grp.id,
              onBack: () {},
              onDeleted: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Group Info'), findsOneWidget);
      expect(find.text('Test Group'), findsOneWidget);
      ctrl.dispose();
    });
  });

  group('Auto-Update Toggle Persistence & SHA256SUMS Gate', () {
    test('Auto-update setting persists across reload; OFF blocks auto-check; ON installs ONLY after SHA256SUMS match', () async {
      final tmp = Directory.systemTemp.createTempSync('sotto_autoupd_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      // 1. Persistence check across vault reload
      final store1 = LocalStore(baseDir: tmp);
      store1.initIdentity('Kasra');
      expect(store1.prefs.autoUpdateEnabled, isTrue);
      store1.prefs.autoUpdateEnabled = false;
      store1.save();

      final store2 = LocalStore(baseDir: tmp);
      expect(store2.prefs.autoUpdateEnabled, isFalse);

      final fakeReleaseJson = <String, dynamic>{
        'tag_name': 'v1.4.0',
        'body': 'Auto-update test release',
        'html_url': 'https://github.com/ParshanRa/Sotto-Messenger/releases/tag/v1.4.0',
        'assets': [
          {
            'name': 'Sotto-Setup-x64.exe',
            'browser_download_url': 'https://example.invalid/Sotto-Setup-x64.exe',
          },
          {
            'name': 'SHA256SUMS.txt',
            'browser_download_url': 'https://example.invalid/SHA256SUMS.txt',
          },
        ],
      };

      // 2. Auto-Update OFF -> ZERO network fetch, ZERO install
      var fetchCalls = 0;
      var installCalls = 0;
      final resOff = await AppUpdater.runAutoUpdateIfEnabled(
        autoUpdateEnabled: store2.prefs.autoUpdateEnabled,
        saveDir: tmp,
        currentVer: '1.3.1',
        platformOverride: 'windows',
        fetchJsonOverride: () async {
          fetchCalls++;
          return fakeReleaseJson;
        },
        onInstallVerified: (_) async => installCalls++,
      );
      expect(resOff, isNull);
      expect(fetchCalls, 0);
      expect(installCalls, 0);

      // 3. Auto-Update ON + valid SHA256SUMS -> downloads, verifies, and launches installer!
      final goodBytes = Uint8List.fromList(utf8.encode('VALID-SOTTO-INSTALLER-1.4.0'));
      final goodHash = CryptoPrimitives.toHex(CryptoPrimitives.sha256(goodBytes));
      final sumsTxt = Uint8List.fromList(utf8.encode('$goodHash  Sotto-Setup-x64.exe\n'));

      final resOn = await AppUpdater.runAutoUpdateIfEnabled(
        autoUpdateEnabled: true,
        saveDir: tmp,
        currentVer: '1.3.1',
        platformOverride: 'windows',
        fetchJsonOverride: () async {
          fetchCalls++;
          return fakeReleaseJson;
        },
        downloadBytesOverride: (url) async =>
            url.endsWith('SHA256SUMS.txt') ? sumsTxt : goodBytes,
        onInstallVerified: (_) async => installCalls++,
      );
      expect(resOn, isNotNull);
      expect(fetchCalls, 1);
      expect(installCalls, 1);

      // 4. Auto-Update ON + tampered binary (SHA256 mismatch) -> throws and NEVER installs!
      final badBytes = Uint8List.fromList(utf8.encode('TAMPERED-PAYLOAD'));
      var badInstallCalls = 0;
      await expectLater(
        () => AppUpdater.runAutoUpdateIfEnabled(
          autoUpdateEnabled: true,
          saveDir: tmp,
          currentVer: '1.3.1',
          platformOverride: 'windows',
          fetchJsonOverride: () async => fakeReleaseJson,
          downloadBytesOverride: (url) async =>
              url.endsWith('SHA256SUMS.txt') ? sumsTxt : badBytes,
          onInstallVerified: (_) async => badInstallCalls++,
        ),
        throwsA(isA<UpdateIntegrityException>()),
      );
      expect(badInstallCalls, 0);
    });
  });
}
