import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:motu_control/api/channel_state.dart';
import 'package:motu_control/components/main_scaffold.dart';
import 'package:motu_control/utils/screen.dart';
import 'package:motu_control/utils/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

///
/// View and edit the saved settings, and export them as a link that applies
/// the same settings in another browser.
///
class SettingsScreen extends StatefulWidget {
  /// The address the exported link points at. Defaults to this page's own.
  final String? baseUrl;

  const SettingsScreen({super.key, this.baseUrl});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  SharedPreferences? _prefs;
  final _controllers = <String, TextEditingController>{};
  InputSettings _initial = InputSettings.defaults();

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      final saved = prefs.getString('settings');
      var settings = InputSettings.defaults();
      if (saved != null) {
        try {
          settings = InputSettings.fromBase64(saved);
        } catch (_) {}
      }
      setState(() {
        _prefs = prefs;
        _initial = settings;
        _text('device').text =
            prefs.getString('apiBaseUrl') ?? settings.deviceUrl ?? '';
      });
    });
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// The saved value of a field, which is what it starts out showing.
  List<int> _savedValue(String key) {
    final aux = RegExp(r'^aux(\d+)\.(chan|group)$').firstMatch(key);
    if (aux != null) {
      final type = aux[2] == 'chan' ? ChannelType.chan : ChannelType.group;
      return _initial.auxInputList[type]?[int.parse(aux[1]!)] ?? [];
    }
    final group = RegExp(r'^group(\d+)\.chan$').firstMatch(key);
    if (group != null) {
      return _initial.groupInputList[int.parse(group[1]!)] ?? [];
    }
    return switch (key) {
      'auxList' => _initial.auxList,
      'groupList' => _initial.groupList,
      _ => [],
    };
  }

  TextEditingController _text(String key) {
    return _controllers.putIfAbsent(
      key,
      () => TextEditingController(text: formatRanges(_savedValue(key))),
    );
  }

  List<int> _list(String key) => parseRanges(_text(key).text);

  /// The settings as currently typed. Throws a [FormatException] naming the
  /// first field that does not parse.
  InputSettings _collect() {
    List<int> field(String key, String label) {
      try {
        return _list(key);
      } on FormatException catch (e) {
        throw FormatException('$label: ${e.message}');
      }
    }

    final auxes = field('auxList', 'Aux mixes');
    final groups = field('groupList', 'Group mixes');
    return InputSettings(
      deviceUrl: _text('device').text.trim(),
      auxList: auxes,
      groupList: groups,
      auxInputList: {
        ChannelType.chan: {
          for (final a in auxes) a: field('aux$a.chan', 'Aux $a channels'),
        },
        ChannelType.group: {
          for (final a in auxes) a: field('aux$a.group', 'Aux $a groups'),
        },
      },
      groupInputList: {
        for (final g in groups) g: field('group$g.chan', 'Group $g channels'),
      },
    );
  }

  String _link(InputSettings s) {
    final base = widget.baseUrl ?? Uri.base.removeFragment().toString();
    final aux = s.auxList.isNotEmpty ? s.auxList.first : 0;
    return '$base#/${Screen.aux.name}/$aux?settings=${s.toBase64()}';
  }

  Future<void> _save(InputSettings s) async {
    final prefs = _prefs!;
    await prefs.setString('settings', s.toBase64());
    if (s.deviceUrl != null && s.deviceUrl!.isNotEmpty) {
      await prefs.setString('apiBaseUrl', s.deviceUrl!);
    }
    if (!mounted) return;
    context.go('/${Screen.mixer.name}/0');
  }

  Widget _field(String key, String label, {String? hint}) {
    String? error;
    try {
      _list(key);
    } on FormatException catch (e) {
      error = e.message;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        key: Key(key),
        controller: _text(key),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint ?? 'e.g. 0-15,27,34-44',
          errorText: error,
          border: const OutlineInputBorder(),
        ),
        onChanged: (_) => setState(() {}),
      ),
    );
  }

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: Text(text, style: Theme.of(context).textTheme.titleLarge),
      );

  @override
  Widget build(BuildContext context) {
    if (_prefs == null) {
      return const MainScaffold(
          body: Center(child: CircularProgressIndicator()));
    }

    InputSettings? current;
    String? problem;
    try {
      current = _collect();
    } on FormatException catch (e) {
      problem = e.message;
    }

    // The per-mix fields follow whatever mixes are listed above them.
    List<int> listOrEmpty(String key) {
      try {
        return _list(key);
      } on FormatException {
        return [];
      }
    }

    final auxes = listOrEmpty('auxList');
    final groups = listOrEmpty('groupList');

    final link = current != null ? _link(current) : null;

    return MainScaffold(
      title: const Text('Settings'),
      body: ListView(
        children: [
          _heading('Device'),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: TextField(
              key: const Key('device'),
              controller: _text('device'),
              decoration: const InputDecoration(
                labelText: 'MOTU datastore URL',
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          _heading('Mixes'),
          _field('auxList', 'Aux mixes', hint: 'e.g. 0,2,4'),
          _field('groupList', 'Group mixes', hint: 'e.g. 0'),
          for (final a in auxes) ...[
            _heading('Aux $a'),
            _field('aux$a.chan', 'Channels'),
            _field('aux$a.group', 'Groups'),
          ],
          for (final g in groups) ...[
            _heading('Group $g'),
            _field('group$g.chan', 'Channels'),
          ],
          _heading('Share'),
          if (problem != null)
            Text(problem,
                style: TextStyle(color: Theme.of(context).colorScheme.error))
          else ...[
            const Text(
                'Opening this link on another device applies these settings there.'),
            const SizedBox(height: 8),
            SelectableText(link!, key: const Key('link')),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              ElevatedButton.icon(
                key: const Key('copy'),
                icon: const Icon(Icons.copy),
                label: const Text('Copy link'),
                onPressed: link == null
                    ? null
                    : () async {
                        await Clipboard.setData(ClipboardData(text: link));
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Link copied')));
                      },
              ),
              const SizedBox(width: 12),
              ElevatedButton.icon(
                key: const Key('save'),
                icon: const Icon(Icons.save),
                label: const Text('Save'),
                onPressed: current == null ? null : () => _save(current!),
              ),
            ],
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
