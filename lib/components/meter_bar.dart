import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:motu_control/api/channel_state.dart';
import 'package:motu_control/api/meters_api.dart';

/// Makes the meters available to the widgets below it (null if there are none).
class MetersScope extends InheritedWidget {
  final MotuMetersApi? meters;

  const MetersScope({super.key, required this.meters, required super.child});

  static MotuMetersApi? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MetersScope>()?.meters;

  @override
  bool updateShouldNotify(MetersScope oldWidget) => meters != oldWidget.meters;
}

/// How far up a meter a level is, 0 to 1, scaled like the MOTU Touch Console's:
/// linear in amplitude from silence to -36 dBFS (18% of the way up), then
/// decibels up to +18.7 dBFS at the top, so 0 dBFS is about 72% up and the
/// mixer's headroom above it shows.
const double meterStartDb = -36;
const double meterMaxDb = 12 * (18 / 32.4 + 1);
const double meterStartOutput = 0.18;

double meterPosition(double level) {
  if (level <= 0) return 0;
  final db = 20 * math.log(level) / math.ln10;
  if (db <= meterStartDb) {
    final start = math.pow(10, meterStartDb / 20) as double;
    return meterStartOutput * level / start;
  }
  return (meterStartOutput +
          (1 - meterStartOutput) *
              (db - meterStartDb) /
              (meterMaxDb - meterStartDb))
      .clamp(0.0, 1.0);
}

///
/// A level meter drawn up a fader: a bar for each side of the strip, green
/// to -18 dBFS, amber to -6 and red above, with the peak hold as a tick (red
/// when it reaches full scale).
///
class MeterBar extends StatelessWidget {
  final MeterReading reading;
  final double height;

  const MeterBar({super.key, required this.reading, required this.height});

  static const double barWidth = 5;
  static const double gap = 2;

  @override
  Widget build(BuildContext context) {
    final width =
        reading.sides.length * barWidth + (reading.sides.length - 1) * gap;
    return CustomPaint(
      size: Size(width, height),
      painter: _MeterPainter(reading),
    );
  }
}

class _MeterPainter extends CustomPainter {
  final MeterReading reading;

  _MeterPainter(this.reading);

  static final double green = meterPosition(0.125); // -18 dBFS
  static final double amber = meterPosition(0.5); // -6 dBFS

  @override
  void paint(Canvas canvas, Size size) {
    final track = Paint()..color = const Color(0xFF2A2A2A);
    for (var i = 0; i < reading.sides.length; i++) {
      final left = i * (MeterBar.barWidth + MeterBar.gap);
      canvas.drawRect(
        Rect.fromLTWH(left, 0, MeterBar.barWidth, size.height),
        track,
      );
      final side = reading.sides[i];
      final level = meterPosition(side.level);
      void zone(double from, double to, Color colour) {
        final top = math.min(level, to);
        if (top <= from) return;
        canvas.drawRect(
          Rect.fromLTRB(
            left,
            size.height * (1 - top),
            left + MeterBar.barWidth,
            size.height * (1 - from),
          ),
          Paint()..color = colour,
        );
      }

      zone(0, green, const Color(0xFF3CC86E));
      zone(green, amber, const Color(0xFFFFCC00));
      zone(amber, 1, const Color(0xFFE62828));

      if (side.peak > 0) {
        final peak = meterPosition(side.peak);
        canvas.drawRect(
          Rect.fromLTWH(left, size.height * (1 - peak), MeterBar.barWidth, 2),
          Paint()
            ..color = side.peak >= 1.0 ? const Color(0xFFE62828) : Colors.white,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_MeterPainter old) => true;
}

///
/// The meter for a channel, redrawn as the levels change. Nothing when there are
/// no meters. [gain] is the fader or send the level goes through.
///
class MeterFor extends StatelessWidget {
  final ChannelState state;
  final double gain;

  /// The gain from the meters, when it depends on the mixer's settings.
  final double Function(MotuMetersApi meters)? gainFor;
  final double height;

  const MeterFor({
    super.key,
    required this.state,
    required this.height,
    this.gain = 1.0,
    this.gainFor,
  });

  @override
  Widget build(BuildContext context) {
    final meters = MetersScope.of(context);
    if (meters == null) return const SizedBox.shrink();
    return ValueListenableBuilder<int>(
      valueListenable: meters.changes,
      builder: (context, _, __) {
        final reading =
            meters.reading(state, gain: gainFor?.call(meters) ?? gain);
        return reading == null
            ? const SizedBox.shrink()
            : MeterBar(reading: reading, height: height);
      },
    );
  }
}
