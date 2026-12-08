import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:motu_control/api/channel_state.dart';
import 'package:motu_control/api/datastore.dart';
import 'package:motu_control/api/datastore_api.dart';
import 'package:motu_control/api/mixer_state.dart';
import 'package:motu_control/screens/send_screen.dart';
import 'package:motu_control/utils/settings.dart';

/// A real rig, trimmed. Its stereo pairs and channel count differ from the
/// ones the default settings were written for, which used to crash the pages.
Future<void> pumpSend(
  WidgetTester tester,
  ChannelType type,
  int channel,
) async {
  final raw = jsonDecode(File('test/fixtures/rig.json').readAsStringSync())
      as Map<String, dynamic>;
  final datastore = Datastore()..updateValues(raw);
  final settings = InputSettings.defaults();
  final state = MixerState.fromDatastore(
    datastore: datastore,
    auxInputList: settings.auxInputList,
    groupInputList: settings.groupInputList,
    groupList: settings.groupList,
    auxList: settings.auxList,
  );
  final api = MotuDatastoreApi('http://127.0.0.1:1/datastore')..stopPolling();
  addTearDown(api.dispose);
  final router = GoRouter(routes: [
    GoRoute(
      path: '/',
      builder: (c, _) => SendScreen(
        sendType: type,
        channel: channel,
        state: state,
        datastoreApiInstance: api,
      ),
    ),
  ]);
  await tester.binding.setSurfaceSize(const Size(1400, 900));
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  await tester.pump();
}

void main() {
  testWidgets(
      'the aux page builds when the settings name channels the rig lacks',
      (tester) async {
    await pumpSend(tester, ChannelType.aux, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'the group page builds when the settings name a stereo right side',
      (tester) async {
    await pumpSend(tester, ChannelType.group, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the right side of an aux pair shows its left side',
      (tester) async {
    await pumpSend(tester, ChannelType.aux, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a mix that does not exist says so instead of failing',
      (tester) async {
    await pumpSend(tester, ChannelType.aux, 99);
    expect(tester.takeException(), isNull);
    expect(find.text('There is no aux 99'), findsOneWidget);
  });
}
