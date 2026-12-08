import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:motu_control/api/channel_state.dart';
import 'package:motu_control/api/datastore.dart';
import 'package:motu_control/screens/settings_screen.dart';
import 'package:motu_control/utils/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

Datastore rig() {
  final raw = jsonDecode(File('test/fixtures/rig.json').readAsStringSync())
      as Map<String, dynamic>;
  return Datastore()..updateValues(raw);
}

void main() {
  test('settings round trip through the settings string', () {
    final s = InputSettings.defaults()..deviceUrl = 'https://x/datastore';
    final back = InputSettings.fromBase64(s.toBase64());
    expect(back.toJson(), s.toJson());
    expect(back.deviceUrl, 'https://x/datastore');
    expect(back.auxInputList[ChannelType.group]![2], [0]);
  });

  test('the datastore lists mixes and inputs by name, left sides only', () {
    final ds = rig();
    final inputs = ds.listInputs();
    final auxes = ds.listMixes(ChannelType.aux);
    expect(inputs, isNotEmpty);
    expect(auxes, isNotEmpty);
    // The right side of a stereo channel is never offered.
    final raw = jsonDecode(File('test/fixtures/rig.json').readAsStringSync())
        as Map<String, dynamic>;
    for (final i in inputs.keys) {
      expect(raw['mix/chan/$i/config/format'], isNot('2:1'));
    }
    expect(inputs.values.every((n) => !n.endsWith(' L')), isTrue);
  });

  group('short links', () {
    final base = Uri.parse('https://h/#/aux/0?s=rig');

    test('load settings/<name>.json next to the app', () async {
      final json = jsonEncode(InputSettings.defaults().toJson());
      Uri? asked;
      final client = MockClient((request) async {
        asked = request.url;
        return http.Response(json, 200);
      });
      final s = await fetchNamedSettings('rig', base, client: client);
      expect(asked.toString(), 'https://h/settings/rig.json');
      expect(s.auxList, InputSettings.defaults().auxList);
      // Saved the same way as a long link's settings.
      expect(InputSettings.fromBase64(s.base64EncodedString!).toJson(),
          s.toJson());
    });

    test('report a missing file and refuse odd names', () async {
      final client = MockClient((_) async => http.Response('no', 404));
      await expectLater(fetchNamedSettings('rig', base, client: client),
          throwsA(contains('HTTP 404')));
      await expectLater(fetchNamedSettings('../x', base, client: client),
          throwsFormatException);
    });
  });

  group('SettingsScreen', () {
    Future<void> pump(
      WidgetTester tester, {
      DatastoreLoader? loader,
      Map<String, Object> prefs = const {},
    }) async {
      SharedPreferences.setMockInitialValues(prefs);
      tester.view.physicalSize = const Size(1200, 6000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final router = GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (c, _) => SettingsScreen(
            baseUrl: 'https://h/',
            loader: loader ?? (_) async => rig(),
          ),
        ),
        GoRoute(path: '/mixer/0', builder: (c, _) => const Text('mixer')),
      ]);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
    }

    InputSettings exported(WidgetTester tester) {
      final link = tester.widget<SelectableText>(find.byKey(const Key('link')));
      return InputSettings.fromBase64(link.data!.split('settings=').last);
    }

    Map<String, Object> savedPrefs(InputSettings s) => {
          'settings': s.toBase64(),
          'apiBaseUrl': 'https://h/motu/datastore',
        };

    InputSettings small() => InputSettings(
          auxList: [0],
          groupList: [],
          auxInputList: {
            ChannelType.chan: {
              0: [0, 1]
            },
            ChannelType.group: {0: []},
          },
          groupInputList: {},
        );

    testWidgets('offers a short link and the JSON beside the full link',
        (tester) async {
      await pump(tester, prefs: savedPrefs(small()));
      expect(tester.widget<SelectableText>(find.byKey(const Key('short'))).data,
          'https://h/#/aux/0?s=rig');
      await tester.enterText(find.byKey(const Key('shortName')), 'vox');
      await tester.pump();
      expect(tester.widget<SelectableText>(find.byKey(const Key('short'))).data,
          'https://h/#/aux/0?s=vox');
      // The full link is still there.
      expect(exported(tester).auxList, [0]);
    });

    testWidgets('connects and offers the mixes by name', (tester) async {
      await pump(tester, prefs: savedPrefs(small()));
      expect(find.byKey(const Key('status')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('status'))).data,
          startsWith('Connected'));
      final aux = rig().listMixes(ChannelType.aux);
      final first = aux.entries.first;
      expect(find.textContaining(first.value), findsWidgets);
      final box = tester
          .widget<CheckboxListTile>(find.byKey(Key('auxMix.${first.key}')));
      expect(box.value, isTrue);
    });

    testWidgets('ticking channels changes the exported link', (tester) async {
      await pump(tester, prefs: savedPrefs(small()));
      await tester.tap(find.textContaining('Aux 0').first);
      await tester.pumpAndSettle();

      final chip = find.byKey(const Key('aux0.chan.6'));
      expect(tester.widget<FilterChip>(chip).selected, isFalse);
      await tester.tap(chip);
      await tester.pump();
      expect(exported(tester).auxInputList[ChannelType.chan]![0], [0, 1, 6]);
      expect(exported(tester).deviceUrl, 'https://h/motu/datastore');

      await tester.tap(find.byKey(const Key('aux0.chan.0')));
      await tester.pump();
      expect(exported(tester).auxInputList[ChannelType.chan]![0], [1, 6]);

      await tester.tap(find.byKey(const Key('aux0.chan.none')));
      await tester.pump();
      expect(exported(tester).auxInputList[ChannelType.chan]![0], isEmpty);
    });

    testWidgets('adding a mix copies the first one; removing drops it',
        (tester) async {
      await pump(tester, prefs: savedPrefs(small()));
      final aux = rig().listMixes(ChannelType.aux).keys.toList();
      final other = aux.firstWhere((a) => a != 0);

      await tester.tap(find.byKey(Key('auxMix.$other')));
      await tester.pump();
      var out = exported(tester);
      expect(out.auxList, [0, other]..sort());
      expect(out.auxInputList[ChannelType.chan]![other], [0, 1]);

      await tester.tap(find.byKey(Key('auxMix.$other')));
      await tester.pump();
      out = exported(tester);
      expect(out.auxList, [0]);
      expect(out.auxInputList[ChannelType.chan]!.containsKey(other), isFalse);
    });

    testWidgets('a device that cannot be read falls back to numbers',
        (tester) async {
      await pump(
        tester,
        loader: (_) async => throw 'no route',
        prefs: savedPrefs(small()),
      );
      expect(tester.widget<Text>(find.byKey(const Key('status'))).data,
          contains('Could not read the device'));
      await tester.tap(find.textContaining('Aux 0').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('aux0.chan.1')), findsOneWidget);
    });

    testWidgets('the JSON editor applies valid settings and rejects bad ones',
        (tester) async {
      await pump(tester, prefs: savedPrefs(small()));
      await tester.tap(find.text('Advanced: edit as JSON'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('json')), '{"nope": 1}');
      await tester.tap(find.byKey(const Key('json.apply')));
      await tester.pump();
      expect(find.textContaining('Not valid settings'), findsOneWidget);
      expect(exported(tester).auxList, [0]);

      final next = InputSettings(
        auxList: [2],
        groupList: [0],
        auxInputList: {
          ChannelType.chan: {
            2: [4, 5]
          },
          ChannelType.group: {
            2: [0]
          },
        },
        groupInputList: {
          0: [16]
        },
      );
      await tester.enterText(
          find.byKey(const Key('json')), jsonEncode(next.toJson()));
      await tester.tap(find.byKey(const Key('json.apply')));
      await tester.pump();
      final out = exported(tester);
      expect(out.auxList, [2]);
      expect(out.groupInputList[0], [16]);
    });

    testWidgets('save stores the settings and device url then leaves',
        (tester) async {
      await pump(tester, prefs: savedPrefs(small()));
      await tester.tap(find.byKey(const Key('save')));
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('apiBaseUrl'), 'https://h/motu/datastore');
      expect(
          InputSettings.fromBase64(prefs.getString('settings')!).auxList, [0]);
      expect(find.text('mixer'), findsOneWidget);
    });
  });
}
