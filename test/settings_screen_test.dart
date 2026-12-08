import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:motu_control/api/channel_state.dart';
import 'package:motu_control/screens/settings_screen.dart';
import 'package:motu_control/utils/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('ranges', () {
    test('parse ranges and single numbers in order without repeats', () {
      expect(parseRanges('0-3, 7,2,10-11'), [0, 1, 2, 3, 7, 10, 11]);
      expect(parseRanges(''), isEmpty);
    });

    test('reject text that is not a range', () {
      for (final bad in ['a', '3-', '5-2', '1-2-3', '-4']) {
        expect(() => parseRanges(bad), throwsFormatException, reason: bad);
      }
    });

    test('format collapses runs of three or more', () {
      expect(formatRanges([0, 1, 2, 3, 7, 10, 11, 12, 20, 21]),
          '0-3,7,10-12,20,21');
      expect(formatRanges([]), '');
    });
  });

  group('InputSettings', () {
    test('round trips through the settings string', () {
      final s = InputSettings.defaults()..deviceUrl = 'https://x/datastore';
      final back = InputSettings.fromBase64(s.toBase64());
      expect(back.toJson(), s.toJson());
      expect(back.deviceUrl, 'https://x/datastore');
      expect(back.auxInputList[ChannelType.group]![2], [0]);
    });
  });

  group('SettingsScreen', () {
    Future<GoRouter> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final router = GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (c, _) => const SettingsScreen(baseUrl: 'https://h/'),
        ),
        GoRoute(path: '/mixer/0', builder: (c, _) => const Text('mixer')),
      ]);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      return router;
    }

    InputSettings exported(WidgetTester tester) {
      final link = tester.widget<SelectableText>(find.byKey(const Key('link')));
      final b64 = link.data!.split('settings=').last;
      return InputSettings.fromBase64(b64);
    }

    testWidgets('shows saved settings and exports an edited link',
        (tester) async {
      final saved = InputSettings.defaults()
        ..auxList = [0, 2]
        ..groupList = [0];
      saved.auxInputList = {
        ChannelType.chan: {
          0: [0, 1, 2, 3],
          2: [5],
        },
        ChannelType.group: {
          0: [0],
          2: [0],
        },
      };
      saved.groupInputList = {
        0: [16, 17]
      };
      SharedPreferences.setMockInitialValues({
        'settings': saved.toBase64(),
        'apiBaseUrl': 'https://h/motu/datastore',
      });
      await pump(tester);

      String text(String key) =>
          tester.widget<TextField>(find.byKey(Key(key))).controller!.text;
      expect(text('device'), 'https://h/motu/datastore');
      expect(text('aux0.chan'), '0-3');
      expect(text('aux2.chan'), '5');

      await tester.enterText(find.byKey(const Key('aux0.chan')), '0-15,27');
      await tester.pump();
      final out = exported(tester);
      expect(out.auxInputList[ChannelType.chan]![0],
          [...List.generate(16, (i) => i), 27]);
      expect(out.deviceUrl, 'https://h/motu/datastore');
      final link = tester.widget<SelectableText>(find.byKey(const Key('link')));
      expect(link.data, startsWith('https://h/#/aux/0?settings='));
    });

    testWidgets('adding a mix adds its fields; bad input blocks saving',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pump(tester);

      await tester.enterText(
          find.byKey(const Key('auxList')), '0,2,4,6,8,10,12,14');
      await tester.pump();
      expect(find.byKey(const Key('aux14.chan')), findsOneWidget);

      await tester.enterText(find.byKey(const Key('aux14.chan')), 'x');
      await tester.pump();
      expect(find.byKey(const Key('link')), findsNothing);
      expect(
          tester
              .widget<ElevatedButton>(find.byKey(const Key('save')))
              .onPressed,
          isNull);
    });

    testWidgets('save stores the settings and device url then leaves',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pump(tester);

      await tester.enterText(find.byKey(const Key('device')), 'https://h/d');
      await tester.enterText(find.byKey(const Key('auxList')), '1');
      await tester.pump();
      await tester.tap(find.byKey(const Key('save')));
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('apiBaseUrl'), 'https://h/d');
      final s = InputSettings.fromBase64(prefs.getString('settings')!);
      expect(s.auxList, [1]);
      expect(
          jsonDecode(utf8.decode(base64Decode(prefs.getString('settings')!)))[
              'deviceUrl'],
          'https://h/d');
      expect(find.text('mixer'), findsOneWidget);
    });
  });
}
