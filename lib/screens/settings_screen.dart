import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:motu_control/api/channel_state.dart';
import 'package:motu_control/api/datastore.dart';
import 'package:motu_control/api/datastore_api.dart';
import 'package:motu_control/components/main_scaffold.dart';
import 'package:motu_control/utils/screen.dart';
import 'package:motu_control/utils/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Reads the device's datastore once, to get the names to pick from.
typedef DatastoreLoader = Future<Datastore> Function(String url);

Future<Datastore> loadDatastoreOnce(String url) async {
  final response = await http
      .get(Uri.parse('$url?client=${MotuDatastoreApi.getClientId()}'))
      .timeout(const Duration(seconds: 15));
  if (response.statusCode != 200) {
    throw 'the device answered HTTP ${response.statusCode}';
  }
  return Datastore()..updateValues(jsonDecode(response.body));
}

///
/// Pick the mixes and the channels in them from what the device has, and
/// export the choices as a link that applies them in another browser.
///
class SettingsScreen extends StatefulWidget {
  /// The address the exported link points at. Defaults to this page's own.
  final String? baseUrl;
  final DatastoreLoader loader;

  const SettingsScreen({
    super.key,
    this.baseUrl,
    this.loader = loadDatastoreOnce,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  SharedPreferences? _prefs;
  final _device = TextEditingController();
  final _json = TextEditingController();
  final _shortName = TextEditingController(text: 'rig');
  InputSettings _s = InputSettings.defaults();

  bool _loading = false;
  String? _status;
  String? _jsonError;
  Map<int, String> _inputs = {};
  Map<int, String> _auxes = {};
  Map<int, String> _groups = {};

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      final saved = prefs.getString('settings');
      var settings = InputSettings.defaults();
      if (saved != null) {
        try {
          settings = InputSettings.fromBase64(saved);
        } catch (_) {
          // Unreadable settings: start again from the defaults.
        }
      }
      setState(() {
        _prefs = prefs;
        _s = settings;
        _device.text =
            prefs.getString('apiBaseUrl') ?? settings.deviceUrl ?? '';
      });
      _syncJson();
      if (_device.text.isNotEmpty) _connect();
    });
  }

  @override
  void dispose() {
    _device.dispose();
    _json.dispose();
    _shortName.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final url = _device.text.trim();
    if (url.isEmpty) return;
    setState(() {
      _loading = true;
      _status = null;
    });
    try {
      final ds = await widget.loader(url);
      if (!mounted) return;
      setState(() {
        _inputs = ds.listInputs();
        _auxes = ds.listMixes(ChannelType.aux);
        _groups = ds.listMixes(ChannelType.group);
        _status = 'Connected: ${_inputs.length} channels, '
            '${_auxes.length} aux mixes, ${_groups.length} groups';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _inputs = {};
        _auxes = {};
        _groups = {};
        _status = 'Could not read the device ($e). '
            'Showing numbers instead of names.';
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  //
  // Choices. Without a device to ask, offer whatever the settings mention.
  //

  Map<int, String> _options(Map<int, String> fromDevice, Iterable<int> used) {
    if (fromDevice.isNotEmpty) return fromDevice;
    final numbers = used.toSet().toList()..sort();
    return {for (final n in numbers) n: ''};
  }

  Map<int, String> get _inputOptions => _options(_inputs, [
        ..._s.auxInputList[ChannelType.chan]!.values.expand((e) => e),
        ..._s.groupInputList.values.expand((e) => e),
      ]);
  Map<int, String> get _auxOptions => _options(_auxes, _s.auxList);
  Map<int, String> get _groupOptions => _options(_groups, [
        ..._s.groupList,
        ..._s.auxInputList[ChannelType.group]!.values.expand((e) => e),
      ]);

  String _label(int index, String name) =>
      name.isEmpty ? '$index' : '$index  $name';

  List<int> _toggled(List<int> list, int value, bool on) {
    final set = {...list};
    on ? set.add(value) : set.remove(value);
    return set.toList()..sort();
  }

  void _change(VoidCallback edit) {
    setState(edit);
    _syncJson();
  }

  void _toggleAux(int aux, bool on) => _change(() {
        final chans = _s.auxInputList[ChannelType.chan]!;
        final groups = _s.auxInputList[ChannelType.group]!;
        if (on) {
          // A new mix starts out like the first one, which is usually close.
          final like = _s.auxList.isEmpty ? null : _s.auxList.first;
          chans[aux] = [...?chans[like]];
          groups[aux] = [...?groups[like]];
        } else {
          chans.remove(aux);
          groups.remove(aux);
        }
        _s.auxList = _toggled(_s.auxList, aux, on);
      });

  void _toggleGroup(int group, bool on) => _change(() {
        if (on) {
          _s.groupInputList[group] = [];
        } else {
          _s.groupInputList.remove(group);
        }
        _s.groupList = _toggled(_s.groupList, group, on);
      });

  void _setAux(ChannelType type, int aux, List<int> value) =>
      _change(() => _s.auxInputList[type]![aux] = value);

  void _setGroup(int group, List<int> value) =>
      _change(() => _s.groupInputList[group] = value);

  //
  // Export and save
  //

  InputSettings get _current {
    final url = _device.text.trim();
    return InputSettings(
      deviceUrl: url.isEmpty ? null : url,
      auxList: _s.auxList,
      groupList: _s.groupList,
      auxInputList: _s.auxInputList,
      groupInputList: _s.groupInputList,
    );
  }

  String get _link {
    final base = widget.baseUrl ?? Uri.base.removeFragment().toString();
    final aux = _s.auxList.isNotEmpty ? _s.auxList.first : 0;
    return '$base#/${Screen.aux.name}/$aux?settings=${_current.toBase64()}';
  }

  /// The short form, which needs `settings/<name>.json` on the server.
  String get _shortLink {
    final base = widget.baseUrl ?? Uri.base.removeFragment().toString();
    final aux = _s.auxList.isNotEmpty ? _s.auxList.first : 0;
    return '$base#/${Screen.aux.name}/$aux?s=${_shortName.text.trim()}';
  }

  Future<void> _copy(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _syncJson() {
    _json.text = const JsonEncoder.withIndent('  ').convert(_current.toJson());
    _jsonError = null;
  }

  void _applyJson() {
    try {
      final parsed = InputSettings.fromJson(
          '', jsonDecode(_json.text) as Map<String, dynamic>);
      // Mixes listed without channel lists still need somewhere to put them.
      for (final type in [ChannelType.chan, ChannelType.group]) {
        parsed.auxInputList.putIfAbsent(type, () => {});
        for (final aux in parsed.auxList) {
          parsed.auxInputList[type]!.putIfAbsent(aux, () => []);
        }
      }
      for (final g in parsed.groupList) {
        parsed.groupInputList.putIfAbsent(g, () => []);
      }
      setState(() {
        _s = parsed;
        if (parsed.deviceUrl != null) _device.text = parsed.deviceUrl!;
        _jsonError = null;
      });
      _syncJson();
    } catch (e) {
      setState(() => _jsonError = 'Not valid settings: $e');
    }
  }

  Future<void> _save() async {
    final settings = _current;
    final prefs = _prefs!;
    await prefs.setString('settings', settings.toBase64());
    if (settings.deviceUrl != null) {
      await prefs.setString('apiBaseUrl', settings.deviceUrl!);
    }
    if (!mounted) return;
    context.go('/${Screen.mixer.name}/0');
  }

  //
  // Widgets
  //

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 8),
        child: Text(text, style: Theme.of(context).textTheme.titleLarge),
      );

  /// A wrap of chips, one per option, ticked when selected.
  Widget _chips(String keyPrefix, Map<int, String> options, List<int> selected,
      void Function(List<int>) onChanged) {
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final entry in options.entries)
          FilterChip(
            key: Key('$keyPrefix.${entry.key}'),
            label: Text(_label(entry.key, entry.value)),
            selected: selected.contains(entry.key),
            onSelected: (on) => onChanged(_toggled(selected, entry.key, on)),
          ),
      ],
    );
  }

  Widget _quickButtons(String keyPrefix, Map<int, String> options,
      void Function(List<int>) onChanged) {
    return Row(children: [
      TextButton(
        key: Key('$keyPrefix.all'),
        onPressed: () => onChanged(options.keys.toList()..sort()),
        child: const Text('All'),
      ),
      TextButton(
        key: Key('$keyPrefix.none'),
        onPressed: () => onChanged([]),
        child: const Text('None'),
      ),
    ]);
  }

  Widget _picker(String keyPrefix, String title, Map<int, String> options,
      List<int> selected, void Function(List<int>) onChanged) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(width: 8),
            _quickButtons(keyPrefix, options, onChanged),
          ]),
          _chips(keyPrefix, options, selected, onChanged),
        ],
      ),
    );
  }

  Widget _mixList({
    required String keyPrefix,
    required String title,
    required Map<int, String> options,
    required List<int> selected,
    required void Function(int, bool) onToggle,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(title),
        for (final entry in options.entries)
          CheckboxListTile(
            key: Key('$keyPrefix.${entry.key}'),
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(_label(entry.key, entry.value)),
            value: selected.contains(entry.key),
            onChanged: (on) => onToggle(entry.key, on ?? false),
          ),
      ],
    );
  }

  Widget _mixSettings(String title, List<Widget> pickers) => Card(
        child: ExpansionTile(
          title: Text(title),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: pickers,
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (_prefs == null) {
      return const MainScaffold(
          title: Text('Settings'),
          body: Center(child: CircularProgressIndicator()));
    }

    final inputs = _inputOptions;
    final auxes = _auxOptions;
    final groups = _groupOptions;
    final canSave = _s.auxList.isNotEmpty || _s.groupList.isNotEmpty;

    return MainScaffold(
      title: const Text('Settings'),
      body: ListView(
        children: [
          _heading('Device'),
          Row(children: [
            Expanded(
              child: TextField(
                key: const Key('device'),
                controller: _device,
                decoration: const InputDecoration(
                  labelText: 'MOTU datastore URL',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _connect(),
              ),
            ),
            const SizedBox(width: 12),
            ElevatedButton(
              key: const Key('connect'),
              onPressed: _loading ? null : _connect,
              child: const Text('Connect'),
            ),
          ]),
          if (_loading) const LinearProgressIndicator(),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_status!, key: const Key('status')),
            ),
          _mixList(
            keyPrefix: 'auxMix',
            title: 'Headphone (aux) mixes',
            options: auxes,
            selected: _s.auxList,
            onToggle: _toggleAux,
          ),
          _mixList(
            keyPrefix: 'groupMix',
            title: 'Group mixes',
            options: groups,
            selected: _s.groupList,
            onToggle: _toggleGroup,
          ),
          if (_s.auxList.isNotEmpty || _s.groupList.isNotEmpty)
            _heading('What each mix contains'),
          for (final a in _s.auxList)
            _mixSettings('Aux $a  ${auxes[a] ?? ''}', [
              _picker(
                  'aux$a.chan',
                  'Channels',
                  inputs,
                  _s.auxInputList[ChannelType.chan]![a] ?? [],
                  (v) => _setAux(ChannelType.chan, a, v)),
              _picker(
                  'aux$a.group',
                  'Groups',
                  groups,
                  _s.auxInputList[ChannelType.group]![a] ?? [],
                  (v) => _setAux(ChannelType.group, a, v)),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: Key('aux$a.copy'),
                  icon: const Icon(Icons.copy_all),
                  label: const Text('Use for every aux mix'),
                  onPressed: () => _change(() {
                    for (final other in _s.auxList) {
                      for (final type in [
                        ChannelType.chan,
                        ChannelType.group
                      ]) {
                        _s.auxInputList[type]![other] = [
                          ...?_s.auxInputList[type]![a]
                        ];
                      }
                    }
                  }),
                ),
              ),
            ]),
          for (final g in _s.groupList)
            _mixSettings('Group $g  ${groups[g] ?? ''}', [
              _picker('group$g.chan', 'Channels', inputs,
                  _s.groupInputList[g] ?? [], (v) => _setGroup(g, v)),
            ]),
          _heading('Share'),
          const Text('Short link, for QR codes and labels. It loads '
              'settings/<name>.json from the server, so that file has to '
              'contain these settings: use Copy JSON and add it to the '
              'Ansible role.'),
          const SizedBox(height: 8),
          Row(children: [
            SizedBox(
              width: 160,
              child: TextField(
                key: const Key('shortName'),
                controller: _shortName,
                decoration: const InputDecoration(
                  labelText: 'Settings name',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
                child: SelectableText(_shortLink, key: const Key('short'))),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            ElevatedButton.icon(
              key: const Key('copyShort'),
              icon: const Icon(Icons.copy),
              label: const Text('Copy short link'),
              onPressed: () => _copy(_shortLink, 'Short link copied'),
            ),
            const SizedBox(width: 12),
            ElevatedButton.icon(
              key: const Key('copyJson'),
              icon: const Icon(Icons.data_object),
              label: const Text('Copy JSON'),
              onPressed: () => _copy(
                  const JsonEncoder.withIndent('  ').convert(_current.toJson()),
                  'Settings JSON copied'),
            ),
          ]),
          const SizedBox(height: 16),
          const Text('Full link, which carries the settings in the link '
              'itself and needs nothing on the server:'),
          const SizedBox(height: 8),
          SelectableText(_link, key: const Key('link')),
          const SizedBox(height: 16),
          Row(children: [
            ElevatedButton.icon(
              key: const Key('copy'),
              icon: const Icon(Icons.copy),
              label: const Text('Copy full link'),
              onPressed: () => _copy(_link, 'Link copied'),
            ),
            const SizedBox(width: 12),
            ElevatedButton.icon(
              key: const Key('save'),
              icon: const Icon(Icons.save),
              label: const Text('Save'),
              onPressed: canSave ? _save : null,
            ),
          ]),
          const SizedBox(height: 16),
          ExpansionTile(
            title: const Text('Advanced: edit as JSON'),
            childrenPadding: const EdgeInsets.only(bottom: 8),
            children: [
              TextField(
                key: const Key('json'),
                controller: _json,
                maxLines: 12,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  errorText: _jsonError,
                ),
              ),
              Row(children: [
                TextButton(
                  key: const Key('json.apply'),
                  onPressed: _applyJson,
                  child: const Text('Apply JSON'),
                ),
                TextButton(
                  onPressed: () => setState(_syncJson),
                  child: const Text('Reset to selections'),
                ),
              ]),
            ],
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
