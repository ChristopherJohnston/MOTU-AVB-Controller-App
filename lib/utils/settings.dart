import 'package:motu_control/api/channel_state.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;

// In Touch console, fader visibility is stored in browser local storage
// at touch-console_faderVisibility

// Channels to show as inputs to each aux.

ChannelType? channelTypeFromString(String? channel) {
  return ChannelType.values.firstWhere(
    (e) => e.toString().split('.').last == channel,
    orElse: () => ChannelType.chan, // Default value if no match is found
  );
}

class InputSettings {
  Map<ChannelType, Map<int, List<int>>> auxInputList;
  Map<int, List<int>> groupInputList;
  List<int> groupList;
  List<int> auxList;
  String? deviceUrl;
  String? base64EncodedString;

  // Constructor
  InputSettings({
    required this.auxInputList,
    required this.groupInputList,
    required this.groupList,
    required this.auxList,
    this.deviceUrl,
    this.base64EncodedString,
  });

  factory InputSettings.defaults() {
    Map<ChannelType, Map<int, List<int>>> auxInputList = {
      ChannelType.chan: {
        0: [0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 23, 35],
        2: [0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 23, 35],
        4: [0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 23, 35],
        6: [0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 23, 35],
        8: [0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 23, 35],
        10: [0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 23, 35],
        12: [0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 23, 35],
      },
      ChannelType.group: {
        0: [0],
        2: [0],
        4: [0],
        6: [0],
        8: [0],
        10: [0],
        12: [0],
      }
    };

    // Channels to show as inputs to each group.
    Map<int, List<int>> groupInputList = {
      0: [24, 25, 26, 27, 28, 29, 30, 31, 32, 34],
      2: [],
      4: [],
    };

    // Active Groups
    List<int> groupList = [0, 2, 4];

    // Active Auxes
    List<int> auxList = [0, 2, 4, 6, 8, 10, 12];
    return InputSettings(
      auxInputList: auxInputList,
      groupInputList: groupInputList,
      groupList: groupList,
      auxList: auxList,
    );
  }

  ///
  /// Create a settings object from the provided json.
  ///
  factory InputSettings.fromJson(
      String base64EncodedString, Map<String, dynamic> json) {
    String? deviceUrl = json['deviceUrl'];

    Map<ChannelType, Map<int, List<int>>> auxInputList = {};
    if (json['auxInputList'] != null) {
      json['auxInputList'].forEach((key, value) {
        ChannelType? channelType = channelTypeFromString(key);
        if (channelType != null) {
          Map<int, List<int>> channelData = {};
          (value as Map<String, dynamic>).forEach((chanKey, chanValue) {
            channelData[int.parse(chanKey)] = List<int>.from(chanValue);
          });
          auxInputList[channelType] = channelData;
        }
      });
    }

    Map<int, List<int>> groupInputList = {};
    if (json['groupInputList'] != null) {
      (json['groupInputList'] as Map<String, dynamic>).forEach((key, value) {
        groupInputList[int.parse(key)] = List<int>.from(value);
      });
    }

    List<int> groupList = List<int>.from(json['groupList']);
    List<int> auxList = List<int>.from(json['auxList']);

    return InputSettings(
      auxInputList: auxInputList,
      groupInputList: groupInputList,
      groupList: groupList,
      auxList: auxList,
      deviceUrl: deviceUrl,
      base64EncodedString: base64EncodedString,
    );
  }

  /// The settings as the json that [fromJson] reads back.
  Map<String, dynamic> toJson() {
    Map<String, List<int>> keyed(Map<int, List<int>> m) =>
        m.map((k, v) => MapEntry(k.toString(), v));
    return {
      if (deviceUrl != null && deviceUrl!.isNotEmpty) 'deviceUrl': deviceUrl,
      'auxList': auxList,
      'groupList': groupList,
      'groupInputList': keyed(groupInputList),
      'auxInputList': auxInputList.map((t, m) => MapEntry(t.name, keyed(m))),
    };
  }

  /// The string used in the `settings` query parameter.
  String toBase64() => base64Encode(utf8.encode(jsonEncode(toJson())));

  factory InputSettings.fromBase64(String base64EncodedString) {
    final json = jsonDecode(utf8.decode(base64Decode(base64EncodedString)));
    return InputSettings.fromJson(base64EncodedString, json);
  }
}

/// Names allowed in a short link, which are also file names on the server.
final _shortName = RegExp(r'^[A-Za-z0-9_-]+$');

///
/// Load the settings a short link names, i.e. `settings/<name>.json` next to
/// the app. [base] is where the app is served from.
///
Future<InputSettings> fetchNamedSettings(
  String name,
  Uri base, {
  http.Client? client,
}) async {
  if (!_shortName.hasMatch(name)) {
    throw FormatException('"$name" is not a valid settings name');
  }
  final uri = base.removeFragment().resolve('settings/$name.json');
  final response = await (client?.get(uri) ?? http.get(uri))
      .timeout(const Duration(seconds: 10));
  if (response.statusCode != 200) {
    throw 'settings/$name.json: HTTP ${response.statusCode}';
  }
  final settings = InputSettings.fromJson(
      '', jsonDecode(response.body) as Map<String, dynamic>);
  settings.base64EncodedString = settings.toBase64();
  return settings;
}
