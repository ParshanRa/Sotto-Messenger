import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sotto/crypto/sotto_id.dart';
import 'package:sotto/data/local_store.dart';
import 'package:sotto/net/peer_node.dart';
import 'package:sotto/platform/native_bridge.dart';
import 'package:sotto/ui/app_controller.dart';
import 'package:sotto/ui/screens/chat_screen.dart';
import 'package:sotto/ui/sotto_theme.dart';

void main() {
  group('Voice Recording Gestures (ChatScreen)', () {
    Widget buildHarness(
      AppController ctrl,
      String peerId, {
      required Future<bool> Function() onStart,
      required Future<PickedMediaFile?> Function() onStop,
      required Future<void> Function() onCancel,
    }) {
      final pal = SottoThemes.get('light');
      return MaterialApp(
        theme: SottoThemes.buildThemeData(pal),
        home: Directionality(
          textDirection: ctrl.isRtl ? TextDirection.rtl : TextDirection.ltr,
          child: ChatScreen(
            ctrl: ctrl,
            peerId: peerId,
            onBack: () {},
            onOpenProfile: () {},
            onStartVoiceOverride: onStart,
            onStopVoiceOverride: onStop,
            onCancelVoiceOverride: onCancel,
          ),
        ),
      );
    }

    testWidgets('Hold & release stops recording and sends voice note', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('sotto_voice_send_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final ctrl = AppController.create(baseDir: tmp, autoStartNetwork: false);
      ctrl.completeOnboarding('Tester');
      final selfId = ctrl.store.contacts.first.id;

      var starts = 0;
      var stops = 0;
      var cancels = 0;

      await tester.pumpWidget(
        buildHarness(
          ctrl,
          selfId,
          onStart: () async {
            starts++;
            return true;
          },
          onStop: () async {
            stops++;
            return PickedMediaFile(
              name: 'voice_test.m4a',
              mime: 'audio/mp4',
              bytes: Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
              durationSec: 2,
            );
          },
          onCancel: () async => cancels++,
        ),
      );
      await tester.pumpAndSettle();

      final micFinder = find.byKey(const ValueKey('voice_mic_listener'));
      expect(micFinder, findsOneWidget);

      final center = tester.getCenter(micFinder);
      final gesture = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 50));
      // Hold > 420ms real wall time for 300ms tap-vs-hold check
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 420)));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(starts, 1);
      expect(stops, 1);
      expect(cancels, 0);
      final voiceMsgs = ctrl.store.getMessages(selfId).where((m) => m.kind == 'voice').toList();
      expect(voiceMsgs.length, 1);
      ctrl.dispose();
    });

    testWidgets('Hold & slide sideways cancels recording (RTL right & LTR left)', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('sotto_voice_cancel_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final ctrl = AppController.create(baseDir: tmp, autoStartNetwork: false);
      ctrl.store.prefs.language = 'fa';
      ctrl.completeOnboarding('کسرا');
      final selfId = ctrl.store.contacts.first.id;

      var starts = 0;
      var stops = 0;
      var cancels = 0;

      await tester.pumpWidget(
        buildHarness(
          ctrl,
          selfId,
          onStart: () async {
            starts++;
            return true;
          },
          onStop: () async {
            stops++;
            return null;
          },
          onCancel: () async => cancels++,
        ),
      );
      await tester.pumpAndSettle();

      final micFinder = find.byKey(const ValueKey('voice_mic_listener'));
      final center = tester.getCenter(micFinder);
      final gesture = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 50));
      // Slide RIGHT in Persian RTL past cancel threshold
      await gesture.moveBy(const Offset(100, 0));
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(starts, 1);
      expect(cancels, 1);
      expect(stops, 0);
      expect(ctrl.store.getMessages(selfId).where((m) => m.kind == 'voice'), isEmpty);
      ctrl.dispose();
    });

    testWidgets('Hold & slide up locks recording; release keeps recording until Send tapped', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('sotto_voice_lock_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final ctrl = AppController.create(baseDir: tmp, autoStartNetwork: false);
      ctrl.completeOnboarding('Tester');
      final selfId = ctrl.store.contacts.first.id;

      var starts = 0;
      var stops = 0;
      var cancels = 0;

      await tester.pumpWidget(
        buildHarness(
          ctrl,
          selfId,
          onStart: () async {
            starts++;
            return true;
          },
          onStop: () async {
            stops++;
            return PickedMediaFile(
              name: 'voice_locked.m4a',
              mime: 'audio/mp4',
              bytes: Uint8List.fromList([9, 8, 7, 6]),
              durationSec: 3,
            );
          },
          onCancel: () async => cancels++,
        ),
      );
      await tester.pumpAndSettle();

      final micFinder = find.byKey(const ValueKey('voice_mic_listener'));
      final center = tester.getCenter(micFinder);
      final gesture = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 50));
      // Slide UP past lock threshold (-65px)
      await gesture.moveBy(const Offset(0, -85));
      await tester.pump(const Duration(milliseconds: 50));
      // Release finger -> must STAY locked, NOT stop yet!
      await gesture.up();
      await tester.pump();

      expect(starts, 1);
      expect(stops, 0);
      expect(cancels, 0);
      expect(find.byKey(const ValueKey('voice_locked_send_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice_discard_btn')), findsOneWidget);

      // Tap locked Send button -> stops and sends voice note!
      await tester.tap(find.byKey(const ValueKey('voice_locked_send_btn')));
      await tester.pumpAndSettle();

      expect(stops, 1);
      expect(ctrl.store.getMessages(selfId).where((m) => m.kind == 'voice').length, 1);
      ctrl.dispose();
    });
  });

  group('Immediate Contact Name Sync', () {
    test('Placeholder names never overwrite real names, and real names immediately replace placeholders', () {
      final tmp = Directory.systemTemp.createTempSync('sotto_name_sync_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final store = LocalStore(baseDir: tmp);
      store.initIdentity('Kasra');

      final peerPub = Uint8List.fromList(List.generate(32, (i) => i + 10));
      final c1 = store.upsertContact(peerPub, 'Contact 0a0b0c', 48291, []);
      expect(LocalStore.isPlaceholderName(c1.name), isTrue);

      // Real name arrives -> immediately replaces placeholder
      final c2 = store.upsertContact(peerPub, 'Omid', 48291, []);
      expect(c2.name, 'Omid');

      // Later fallback with placeholder -> NEVER overwrites real name
      final c3 = store.upsertContact(peerPub, 'Contact 0a0b0c', 48291, []);
      expect(c3.name, 'Omid');
    });

    test('Two PeerNodes exchange real display names immediately upon connectByAddress', () async {
      final tmpA = Directory.systemTemp.createTempSync('sotto_peer_a_');
      final tmpB = Directory.systemTemp.createTempSync('sotto_peer_b_');
      addTearDown(() {
        if (tmpA.existsSync()) tmpA.deleteSync(recursive: true);
        if (tmpB.existsSync()) tmpB.deleteSync(recursive: true);
      });

      final storeA = LocalStore(baseDir: tmpA);
      storeA.prefs.dhtEnabled = false;
      storeA.prefs.blindRelaysEnabled = false;
      storeA.prefs.listenPort = 49111;
      storeA.initIdentity('Kasra');
      storeA.updateProfile('Kasra', 'Founder', null);

      final storeB = LocalStore(baseDir: tmpB);
      storeB.prefs.dhtEnabled = false;
      storeB.prefs.blindRelaysEnabled = false;
      storeB.prefs.listenPort = 49112;
      storeB.initIdentity('Omid');
      storeB.updateProfile('Omid', 'Developer', null);

      final nodeA = PeerNode(storeA);
      final nodeB = PeerNode(storeB);
      addTearDown(() {
        nodeA.stop();
        nodeB.stop();
      });

      await nodeA.start();
      await nodeB.start();

      // Wait briefly for TCP listeners to bind
      for (var i = 0; i < 20 && (nodeA.listenPort <= 0 || nodeB.listenPort <= 0); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      // Alice generates a real 128-bit burn-token SOT-ID; Bob connects -> MUST immediately get 'Kasra'!
      final invite = SottoId.encode(
        '127.0.0.1',
        nodeA.listenPort,
        storeA.createOneTimeToken(),
        pub32: storeA.me!.pubKey,
      )!;
      final addedOnB = await nodeB.connectByAddress(invite);
      expect(addedOnB.name, 'Kasra');
      expect(LocalStore.isPlaceholderName(addedOnB.name), isFalse);

      // And Alice must immediately have Bob's real name ('Omid')!
      var addedOnA = storeA.findContact(storeB.me!.pubHex);
      for (var i = 0; i < 40 && (addedOnA == null || addedOnA.name != 'Omid'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        addedOnA = storeA.findContact(storeB.me!.pubHex);
      }
      expect(addedOnA, isNotNull);
      expect(addedOnA!.name, 'Omid');
    });
  });
}
