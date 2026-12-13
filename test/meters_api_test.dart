import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:motu_control/api/channel_state.dart';
import 'package:motu_control/api/datastore.dart';
import 'package:motu_control/api/meters_api.dart';
import 'package:motu_control/components/meter_bar.dart';

/// A 1248's mixer banks: Post FX 44, reverb 2, group 6, main 2, aux 14, monitor 2.
Datastore mixer() {
  final ds = Datastore();
  final banks = {
    23: ['Mix Post FX', 44],
    24: ['Mix Reverb', 2],
    25: ['Mix Group', 6],
    26: ['Mix Main', 2],
    27: ['Mix Aux', 14],
    28: ['Mix Monitor', 2],
  };
  final values = <String, dynamic>{
    'ext/ibankDisplayOrder': banks.keys.join(':'),
  };
  banks.forEach((number, bank) {
    values['ext/ibank/$number/name'] = bank[0];
    values['ext/ibank/$number/calcCh'] = bank[1];
  });
  ds.updateValues(values);
  return ds;
}

ChannelState channel(ChannelType type, int index, {bool stereo = false}) =>
    ChannelState(
      index: index,
      type: type,
      name: 'x',
      channelValues: ChannelValues(),
      format: [stereo ? 2 : 1, 0],
    );

List<int> slot(Map<int, int> entries) {
  final levels = List<int>.filled(70, 0);
  entries.forEach((i, v) => levels[i] = v);
  return levels;
}

MotuMetersApi api({http.Client? client}) => MotuMetersApi(
      'http://device/datastore',
      datastore: mixer,
      client: client,
    );

void main() {
  test('the meters are next to the datastore', () {
    expect(MotuMetersApi.metersUrlFor('http://1248/datastore'),
        'http://1248/meters?meters=mix/level');
    expect(MotuMetersApi.metersUrlFor('/motu/datastore/'),
        '/motu/meters?meters=mix/level');
    expect(MotuMetersApi.metersUrlFor('http://1248/something'), isNull);
  });

  test('the layout follows the mixer banks, in bank order', () {
    final layout = MeterLayout.fromDatastore(mixer());
    expect(layout.offsets, {
      'Mix Post FX': 0,
      'Mix Reverb': 44,
      'Mix Group': 46,
      'Mix Main': 52,
      'Mix Aux': 54,
      'Mix Monitor': 68,
    });
    expect(layout.entries(ChannelType.chan, 3, false), [3]);
    expect(layout.entries(ChannelType.chan, 3, true), [3, 4]);
    expect(layout.entries(ChannelType.group, 1, true), [48, 49]);
    expect(layout.entries(ChannelType.main, 0, true), [52, 53]);
    expect(layout.entries(ChannelType.aux, 2, true), [56, 57]);
    expect(layout.entries(ChannelType.monitor, 0, true), [68, 69]);
  });

  test('there is no reading until the interface has answered', () {
    expect(api().reading(channel(ChannelType.chan, 0)), isNull);
  });

  test('a reply of frames lifts a meter to the loudest at once', () {
    final meters = api();
    meters.apply({
      'mix/level/0': slot({0: 100}),
      'mix/level/1': slot({0: 800}),
      'mix/level/2': slot({0: 300}),
    });
    expect(meters.reading(channel(ChannelType.chan, 0))!.level, 0.8);
  });

  test(
      'a meter falls by 0.6 for each frame, and the peak is held for 45 frames',
      () {
    final meters = api();
    meters.apply({
      'mix/level/0': slot({0: 800})
    });
    // two silent frames in one reply: two steps of falling, as at any poll rate
    meters.apply({
      'mix/level/1': slot({0: 0}),
      'mix/level/2': slot({0: 0}),
    });
    final side = meters.reading(channel(ChannelType.chan, 0))!.sides.single;
    expect(side.level, closeTo(0.8 * 0.6 * 0.6, 1e-9));
    expect(side.peak, 0.8); // held
    // the hold is over after 45 frames, then the peak falls too
    for (var i = 0; i < 50; i++) {
      meters.apply({
        'mix/level/3': slot({0: 0})
      });
    }
    expect(meters.reading(channel(ChannelType.chan, 0))!.sides.single.peak,
        lessThan(0.8));
  });

  test('a frame louder than the meter lifts it again', () {
    final meters = api();
    meters.apply({
      'mix/level/0': slot({0: 800})
    });
    meters.apply({
      'mix/level/1': slot({0: 0}),
      'mix/level/2': slot({0: 500}),
    });
    expect(meters.reading(channel(ChannelType.chan, 0))!.level, 0.5);
  });

  test(
      'a reading is through its fader or send, a stereo strip has two sides, and a bus is a bus',
      () {
    final meters = api();
    meters.apply({
      'mix/level/0': slot({2: 1000, 3: 500, 52: 600, 53: 200, 57: 400}),
    });
    final mono = meters.reading(channel(ChannelType.chan, 2), gain: 0.25)!;
    expect(mono.sides.single.level, 0.25); // -12 dB through a send
    final stereo = meters.reading(channel(ChannelType.chan, 2, stereo: true))!;
    expect(stereo.sides.map((s) => s.level), [1.0, 0.5]);
    expect(
        meters.reading(channel(ChannelType.main, 0))!.sides.map((s) => s.level),
        [0.6, 0.2]);
    // an aux strip that is a stereo pair is metered from both its entries
    expect(
        meters.reading(channel(ChannelType.aux, 3, stereo: true))!.sides.length,
        2);
  });

  test('polling reads the meters from the device and ignores errors', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      expect(request.url.toString(), 'http://device/meters?meters=mix/level');
      if (requests == 1) return http.Response('', 200); // an empty answer
      return http.Response(
          '{"mix/level/0": ${slot({
                0: 640
              }).toString()}, "mix/level/1": ${slot({}).toString()}}',
          200);
    });
    final meters = api(client: client);
    await meters.poll();
    expect(meters.reading(channel(ChannelType.chan, 0)), isNull);
    await meters.poll();
    expect(meters.reading(channel(ChannelType.chan, 0))!.level, 0.64);
    final failing =
        api(client: MockClient((r) async => throw Exception('off')));
    await failing.poll(); // does not throw
    expect(failing.reading(channel(ChannelType.chan, 0)), isNull);
  });

  testWidgets(
      'a channel shows a meter when there are meters, and nothing when there are not',
      (tester) async {
    final meters = api();
    meters.apply({
      'mix/level/0': slot({0: 700})
    });
    final widget = MeterFor(state: channel(ChannelType.chan, 0), height: 100);

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: widget)));
    expect(find.byType(MeterBar), findsNothing); // no scope: no meters

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: MetersScope(meters: meters, child: widget))));
    expect(find.byType(MeterBar), findsOneWidget);

    meters.apply({
      'mix/level/0': slot({0: 100, 1: 900})
    });
    await tester.pump();
    expect(find.byType(MeterBar), findsOneWidget);
  });
}
