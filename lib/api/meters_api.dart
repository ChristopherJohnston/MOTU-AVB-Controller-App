import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:motu_control/api/channel_state.dart';
import 'package:motu_control/api/datastore.dart';
import 'package:motu_control/utils/logging.dart';

///
/// The interface's level meters, as far as is known (MOTU does not document
/// them: see docs/meters.md in the motu_server repository).
///
/// The interface answers `GET /meters?meters=mix/level` with keys
/// `mix/level/N`, each a frame: an array of the mixer's levels (linear
/// amplitude x 1000), written about every 64 ms into a ring of 15. A request
/// that carries the last ETag in `If-None-Match` gets only the frames written
/// since, oldest first (the last is the newest), so a meter takes a step for
/// each frame, whatever the poll rate: it rises to a louder reading at once and
/// falls by a fixed part for each frame, and a peak is held for a while first
/// (as the MOTU Touch Console's meters are). The entries are in the order of
/// the mixer's own banks (Post FX channels, reverb, groups, main, aux, monitor).
/// The levels are before the faders and sends, and before a bus's own fader, so
/// a meter through them is its level times their gains.
///
class MeterSide {
  /// The level now, as linear amplitude (1.0 is full scale).
  final double level;

  /// The loudest of the last second.
  final double peak;

  const MeterSide(this.level, this.peak);
}

/// A meter for a channel: a side for a mono strip, two for a stereo one.
class MeterReading {
  final List<MeterSide> sides;

  const MeterReading(this.sides);

  double get level => sides.map((s) => s.level).reduce(math.max);
}

/// Where each of the mixer's banks starts in a slot, from the datastore.
class MeterLayout {
  static const bankNames = <String>[
    'Mix Post FX',
    'Mix Reverb',
    'Mix Group',
    'Mix Main',
    'Mix Aux',
    'Mix Monitor',
  ];

  final Map<String, int> offsets;

  const MeterLayout(this.offsets);

  static MeterLayout fromDatastore(Datastore datastore) {
    final banks = <int, String>{};
    for (final name in bankNames) {
      final number = datastore.bankNumber('ibank', name);
      if (number != null) banks[number] = name;
    }
    final offsets = <String, int>{};
    var offset = 0;
    for (final number in banks.keys.toList()..sort()) {
      offsets[banks[number]!] = offset;
      final used = datastore.value('ext/ibank/$number/calcCh');
      offset += used is num ? used.toInt() : 0;
    }
    return MeterLayout(offsets);
  }

  /// The slot entries a channel is metered from: one for a mono channel and
  /// two for a stereo one (left and right). Empty if the mixer has no such bank.
  List<int> entries(ChannelType type, int index, bool stereo) {
    int? at(String bank, int entry) {
      final start = offsets[bank];
      return start == null ? null : start + entry;
    }

    final List<int?> found;
    switch (type) {
      case ChannelType.chan:
        found = [
          at('Mix Post FX', index),
          if (stereo) at('Mix Post FX', index + 1)
        ];
      case ChannelType.aux:
        // an aux has an entry for each channel, and a stereo pair is one strip
        found = [at('Mix Aux', index), if (stereo) at('Mix Aux', index + 1)];
      case ChannelType.group:
        found = [at('Mix Group', index * 2), at('Mix Group', index * 2 + 1)];
      case ChannelType.reverb:
        found = [at('Mix Reverb', index * 2), at('Mix Reverb', index * 2 + 1)];
      case ChannelType.main:
        found = [at('Mix Main', 0), at('Mix Main', 1)];
      case ChannelType.monitor:
        found = [at('Mix Monitor', 0), at('Mix Monitor', 1)];
    }
    return found.whereType<int>().toList();
  }
}

///
/// Polls the interface's meters and keeps the latest levels. Listen to
/// [changes] to redraw.
///
class MotuMetersApi {
  static const fullScale = 1000.0;

  /// The part of a level left after one frame of falling (the Touch Console's).
  static const fall = 0.6;

  /// How many frames a peak is held before it falls (about 2.9 seconds).
  static const peakHoldFrames = 45;

  /// A reading counts as clearly louder, so the hold starts again, by this much.
  static const levelEpsilon = 0.01;
  static const peakEpsilon = 0.003;

  /// Below this a level is silence, so it does not fall for ever.
  static const silence = 0.0005;

  final String? metersUrl;
  final Datastore Function() datastore;
  final http.Client _client;
  final Duration interval;

  final changes = ValueNotifier<int>(0);

  final List<_Tracker> _levels = [];
  final List<_Tracker> _peaks = [];
  String? _etag;
  Timer? _timer;
  bool _polling = false;
  bool _disposed = false;

  /// [apiBaseUrl] is the datastore's address (it ends in `/datastore`); the
  /// meters are next to it. Without that shape there are no meters.
  MotuMetersApi(
    String apiBaseUrl, {
    required this.datastore,
    http.Client? client,
    this.interval = const Duration(milliseconds: 125),
  })  : metersUrl = metersUrlFor(apiBaseUrl),
        _client = client ?? http.Client();

  static String? metersUrlFor(String apiBaseUrl) {
    final base = apiBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    return base.endsWith('/datastore')
        ? '${base.substring(0, base.length - '/datastore'.length)}/meters?meters=mix/level'
        : null;
  }

  void start() {
    if (metersUrl == null || _timer != null) return;
    _timer = Timer.periodic(interval, (_) => poll());
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    changes.dispose();
  }

  Future<void> poll() async {
    final url = metersUrl;
    if (url == null || _polling || _disposed) return;
    _polling = true;
    try {
      final headers = <String, String>{
        if (_etag != null) 'If-None-Match': _etag!,
      };
      final response = await _client
          .get(Uri.parse(url), headers: headers)
          .timeout(const Duration(seconds: 3));
      if (response.statusCode != 200 || response.body.trim().isEmpty) return;
      _etag = response.headers['etag'] ?? _etag;
      apply(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (error) {
      _etag =
          null; // the interface's clock starts again when it is power cycled
      logger.d('MotuMetersApi.poll: $error');
    } finally {
      _polling = false;
    }
  }

  /// Take a reply: its `mix/level/N` keys are frames, oldest first (a map keeps
  /// the order they were written in). The loudest reading in the reply lifts a
  /// meter at once, and the other frames let it fall first; so a meter moves
  /// the same at any poll rate.
  void apply(Map<String, dynamic> reply) {
    final frames = <List<double>>[];
    reply.forEach((key, value) {
      if (RegExp(r'^mix/level/\d+$').hasMatch(key) && value is List) {
        frames
            .add(value.map((v) => (v as num).toDouble() / fullScale).toList());
      }
    });
    if (frames.isEmpty) return;

    final entries = frames.first.length;
    while (_levels.length < entries) {
      _levels.add(_Tracker());
      _peaks.add(_Tracker());
    }
    for (var i = 0; i < entries; i++) {
      var loudest = 0.0;
      for (final frame in frames) {
        if (i < frame.length) loudest = math.max(loudest, frame[i]);
      }
      for (var f = 1; f < frames.length; f++) {
        _step(_levels[i], 0, 0, levelEpsilon);
        _step(_peaks[i], 0, peakHoldFrames, peakEpsilon);
      }
      _step(_levels[i], loudest, 0, levelEpsilon);
      _step(_peaks[i], loudest, peakHoldFrames, peakEpsilon);
    }
    changes.value++;
  }

  /// One frame of a meter reading [reading]: a louder reading lifts the level at
  /// once (and starts the hold again if it is clearly louder); otherwise the
  /// level falls, once any hold is over, but not below the reading.
  static void _step(
      _Tracker tracker, double reading, int holdFrames, double epsilon) {
    if (reading > tracker.value + epsilon) tracker.hold = 0;
    if (reading > tracker.value) {
      tracker.value = reading;
      return;
    }
    if (tracker.hold >= holdFrames) tracker.value *= fall;
    tracker.value = math.max(tracker.value, reading);
    if (tracker.value < silence) tracker.value = 0;
    tracker.hold += 1;
  }

  /// The meter for a channel, through [gain] (its fader, or its send: the
  /// interface's meters are before them). Null when there are no meters yet.
  MeterReading? reading(ChannelState state, {double gain = 1.0}) {
    if (_levels.isEmpty) return null;
    final layout = MeterLayout.fromDatastore(datastore());
    final entries = layout.entries(state.type, state.index, state.isStereo);
    final sides = <MeterSide>[
      for (final entry in entries)
        if (entry < _levels.length)
          MeterSide(
            _levels[entry].value * gain,
            math.max(_peaks[entry].value, _levels[entry].value) * gain,
          ),
    ];
    return sides.isEmpty ? null : MeterReading(sides);
  }

  /// The multiplier for a channel's meter through a send into [output] (an aux,
  /// group, reverb or main): the send, and also the channel's own fader unless
  /// that mix is pre-fader, as the Touch Console does it.
  double sendGain(
      ChannelState source, ChannelType type, int index, double send) {
    final prefader =
        datastore().value('mix/${type.name}/$index/matrix/prefader');
    final preFader = prefader is num && prefader > 0;
    return send * (preFader ? 1.0 : source.channelValues.fader);
  }
}

class _Tracker {
  double value = 0;
  int hold = 0;
}
