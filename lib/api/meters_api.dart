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
/// The interface answers `GET /meters?meters=mix/level` with fifteen keys,
/// `mix/level/0` to `mix/level/14`, each an array of the mixer's levels
/// (linear amplitude x 1000). They are a ring of the last second: each new
/// reading rewrites one slot, so the slot that changed since the last poll is
/// the newest, and the loudest of the ring is the peak hold. The entries are in
/// the order of the mixer's own banks (Post FX channels, reverb, groups, main,
/// aux, monitor). The levels are before the faders and sends, so a channel's
/// meter through a send is its level times the send's gain.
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
  static const slotCount = 15;
  static const fullScale = 1000.0;

  /// How much a level falls on each poll (about eight a second).
  static const fall = 0.8;

  final String? metersUrl;
  final Datastore Function() datastore;
  final http.Client _client;
  final Duration interval;

  final changes = ValueNotifier<int>(0);

  final Map<int, List<double>> _ring = {};
  List<double> _latest = const [];
  List<double> _held = const [];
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
    _timer = Timer.periodic(interval, (_) {
      decay();
      changes.value++;
      poll();
    });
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
      final response =
          await _client.get(Uri.parse(url)).timeout(const Duration(seconds: 3));
      if (response.statusCode != 200 || response.body.trim().isEmpty) return;
      apply(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (error) {
      logger.d('MotuMetersApi.poll: $error');
    } finally {
      _polling = false;
    }
  }

  /// Take a reply: the slots that arrived. A reply that changed one slot has a
  /// new newest level; the first has the whole ring, and the loudest is used.
  void apply(Map<String, dynamic> reply) {
    final slots = <int, List<double>>{};
    reply.forEach((key, value) {
      final match = RegExp(r'^mix/level/(\d+)$').firstMatch(key);
      if (match != null && value is List) {
        slots[int.parse(match.group(1)!)] =
            value.map((v) => (v as num).toDouble() / fullScale).toList();
      }
    });
    if (slots.isEmpty) return;

    final changed = slots.entries
        .where((slot) => !listEquals(_ring[slot.key], slot.value))
        .map((slot) => slot.key)
        .toList();
    _ring.addAll(slots);
    // nothing was rewritten since the last poll: the levels are as they were
    if (changed.isEmpty) return;
    // the slot that was rewritten is the newest; with the first reply, or after
    // a gap, several differ and the loudest of them is the best guess at now
    final newest = changed;
    final length = slots.values.first.length;
    _latest = List<double>.generate(length, (i) {
      var level = 0.0;
      for (final key in newest) {
        level = math.max(level, slots[key]![i]);
      }
      return level;
    });
    _held = _held.length == _latest.length
        ? List<double>.generate(length, (i) => math.max(_latest[i], _held[i]))
        : List<double>.of(_latest);
    changes.value++;
  }

  /// One step of fall for the levels that are held up.
  void decay() {
    _held = List<double>.generate(_held.length, (i) {
      final fallen = math.max(_latest[i], _held[i] * fall);
      return fallen < 1 / fullScale ? 0.0 : fallen;
    });
  }

  double _peak(int entry) {
    var peak = 0.0;
    for (final slot in _ring.values) {
      if (entry < slot.length) peak = math.max(peak, slot[entry]);
    }
    return peak;
  }

  /// The meter for a channel, through [gain] (its fader, or its send: the
  /// interface's meters are before them). Null when there are no meters yet.
  MeterReading? reading(ChannelState state, {double gain = 1.0}) {
    if (_held.isEmpty) return null;
    final layout = MeterLayout.fromDatastore(datastore());
    final entries = layout.entries(state.type, state.index, state.isStereo);
    final sides = <MeterSide>[
      for (final entry in entries)
        if (entry < _held.length)
          MeterSide(_held[entry] * gain, _peak(entry) * gain),
    ];
    return sides.isEmpty ? null : MeterReading(sides);
  }
}
