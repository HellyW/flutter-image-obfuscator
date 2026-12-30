import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'param_preset.dart';

/// Local-only settings: last-used parameters + user presets, kept in
/// `<app documents>/settings.json`. Same storage approach as the
/// history cache; nothing leaves the device. A corrupt file falls
/// back to defaults instead of crashing.
class SettingsStore {
  SettingsStore({Directory? rootOverride})
    // The public parameter name differs from the private field.
    // ignore: prefer_initializing_formals
    : _rootOverride = rootOverride;

  static final SettingsStore instance = SettingsStore();

  final Directory? _rootOverride;

  LastUsedParams? _lastUsed;
  List<ParamPreset>? _presets;
  bool _loaded = false;
  Future<void> _queue = Future<void>.value();
  int _sequence = 0;

  Future<File> _file() async {
    final base = _rootOverride ?? await getApplicationDocumentsDirectory();
    await base.create(recursive: true);
    return File('${base.path}/settings.json');
  }

  Future<T> _serialised<T>(Future<T> Function() op) {
    final result = _queue.then((_) => op());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = await _file();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return;
      _lastUsed = LastUsedParams.fromJson(decoded['lastUsed']);
      final rawPresets = decoded['presets'];
      if (rawPresets is List) {
        _presets = [for (final raw in rawPresets) ?ParamPreset.fromJson(raw)];
      }
    } catch (_) {
      // Corrupt settings: defaults, never crash.
      _lastUsed = null;
      _presets = null;
    }
  }

  Future<void> _save() async {
    final file = await _file();
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'lastUsed': _lastUsed?.toJson(),
        'presets': [
          for (final p in _presets ?? const <ParamPreset>[]) p.toJson(),
        ],
      }),
      flush: true,
    );
    await tmp.rename(file.path);
  }

  Future<LastUsedParams?> lastUsed() => _serialised(() async {
    await _load();
    return _lastUsed;
  });

  /// Fire-and-forget friendly: failures are swallowed by callers.
  Future<void> saveLastUsed(LastUsedParams params) => _serialised(() async {
    await _load();
    _lastUsed = params;
    await _save();
  });

  /// User presets only (built-ins live in [builtinPresets]).
  Future<List<ParamPreset>> presets() => _serialised(() async {
    await _load();
    return List.unmodifiable(_presets ?? const []);
  });

  Future<ParamPreset> addPreset({
    required String name,
    required ParamPreset params,
  }) => _serialised(() async {
    await _load();
    final now = DateTime.now();
    final preset = ParamPreset(
      id:
          '${now.microsecondsSinceEpoch.toRadixString(36)}'
          '${(_sequence++).toRadixString(36)}',
      name: name,
      mode: params.mode,
      algorithm: params.algorithm,
      tomatoTimes: params.tomatoTimes,
      logisticKey: params.logisticKey,
      stringKey: params.stringKey,
    );
    _presets = [...?_presets, preset];
    await _save();
    return preset;
  });

  Future<void> deletePreset(String id) => _serialised(() async {
    await _load();
    _presets = [
      for (final p in _presets ?? const <ParamPreset>[])
        if (p.id != id) p,
    ];
    await _save();
  });
}
