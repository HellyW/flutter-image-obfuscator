import 'dart:convert';

import '../obfuscation/obfuscation.dart';

/// A named parameter set (mode + algorithm + key/times) the user can
/// re-apply in one tap. Stored locally only.
class ParamPreset {
  const ParamPreset({
    required this.id,
    required this.name,
    required this.mode,
    required this.algorithm,
    required this.tomatoTimes,
    required this.logisticKey,
    required this.stringKey,
    this.builtin = false,
  });

  final String id;
  final String name;
  final ProcessMode mode;
  final ObfuscationAlgorithm algorithm;
  final int tomatoTimes;
  final double logisticKey;
  final String stringKey;
  final bool builtin;

  ObfuscationOptions get options => ObfuscationOptions(
    tomatoTimes: tomatoTimes,
    logisticKey: logisticKey,
    stringKey: stringKey,
  );

  String get paramLabel => switch (algorithm.keyKind) {
    KeyKind.none => '次数 ×$tomatoTimes',
    KeyKind.logisticDecimal => '密钥 $logisticKey',
    KeyKind.string => stringKey.isEmpty ? '空密钥' : '密钥 $stringKey',
  };

  String get subtitle =>
      '${mode == ProcessMode.encrypt ? '混淆' : '解密'} · '
      '${algorithm.displayName} · $paramLabel';

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'mode': mode.name,
    'algorithm': algorithm.name,
    'tomatoTimes': tomatoTimes,
    'logisticKey': logisticKey,
    'stringKey': stringKey,
  };

  static ParamPreset? fromJson(Object? raw) {
    if (raw is! Map) return null;
    try {
      return ParamPreset(
        id: raw['id'] as String,
        name: raw['name'] as String,
        mode: ProcessMode.values.byName(raw['mode'] as String),
        algorithm: ObfuscationAlgorithm.values.byName(
          raw['algorithm'] as String,
        ),
        tomatoTimes: (raw['tomatoTimes'] as num?)?.toInt() ?? 1,
        logisticKey: (raw['logisticKey'] as num?)?.toDouble() ?? 0.666,
        stringKey: raw['stringKey'] as String? ?? '0.666',
      );
    } catch (_) {
      return null;
    }
  }
}

/// Built-in presets, always available and not deletable.
const builtinPresets = <ParamPreset>[
  ParamPreset(
    id: 'builtin-robust',
    name: '抗转发通用',
    mode: ProcessMode.encrypt,
    algorithm: ObfuscationAlgorithm.robust,
    tomatoTimes: 1,
    logisticKey: 0.666,
    stringKey: '0.666',
    builtin: true,
  ),
  ParamPreset(
    id: 'builtin-tomato',
    name: '小番茄通用',
    mode: ProcessMode.encrypt,
    algorithm: ObfuscationAlgorithm.tomato,
    tomatoTimes: 1,
    logisticKey: 0.666,
    stringKey: '0.666',
    builtin: true,
  ),
  ParamPreset(
    id: 'builtin-picencrypt',
    name: 'PicEncrypt 通用',
    mode: ProcessMode.encrypt,
    algorithm: ObfuscationAlgorithm.picEncryptRowColumn,
    tomatoTimes: 1,
    logisticKey: 0.666,
    stringKey: '0.666',
    builtin: true,
  ),
  ParamPreset(
    id: 'builtin-perpixel',
    name: '逐像素通用',
    mode: ProcessMode.encrypt,
    algorithm: ObfuscationAlgorithm.perPixel,
    tomatoTimes: 1,
    logisticKey: 0.666,
    stringKey: '0.666',
    builtin: true,
  ),
];

/// The last-used parameters, restored on the next launch.
class LastUsedParams {
  const LastUsedParams({
    required this.mode,
    required this.algorithm,
    required this.tomatoTimes,
    required this.logisticKeyText,
    required this.stringKey,
  });

  final ProcessMode mode;
  final ObfuscationAlgorithm algorithm;
  final int tomatoTimes;

  /// Kept as text so a half-typed key survives a restart verbatim.
  final String logisticKeyText;
  final String stringKey;

  Map<String, Object?> toJson() => {
    'mode': mode.name,
    'algorithm': algorithm.name,
    'tomatoTimes': tomatoTimes,
    'logisticKeyText': logisticKeyText,
    'stringKey': stringKey,
  };

  static LastUsedParams? fromJson(Object? raw) {
    if (raw is! Map) return null;
    try {
      return LastUsedParams(
        mode: ProcessMode.values.byName(raw['mode'] as String),
        algorithm: ObfuscationAlgorithm.values.byName(
          raw['algorithm'] as String,
        ),
        tomatoTimes: (raw['tomatoTimes'] as num?)?.toInt() ?? 1,
        logisticKeyText: raw['logisticKeyText'] as String? ?? '0.666',
        stringKey: raw['stringKey'] as String? ?? '0.666',
      );
    } catch (_) {
      return null;
    }
  }
}

/// Parameter 口令: a copyable text token carrying mode + algorithm +
/// key, so a recipient can paste it in the preset sheet and apply
/// the exact parameters. Chosen over PNG metadata because metadata
/// is silently stripped by most chat apps anyway, and an explicit
/// copy/paste makes the key exposure obvious (the token contains
/// the key in plain sight — the UI says so before copying).
const paramTokenPrefix = 'IMGOBF1:';

String encodeParamToken({
  required ProcessMode mode,
  required ObfuscationAlgorithm algorithm,
  required int tomatoTimes,
  required double logisticKey,
  required String stringKey,
}) {
  final payload = jsonEncode({
    'm': mode.name,
    'a': algorithm.name,
    't': tomatoTimes,
    'l': logisticKey,
    's': stringKey,
  });
  return '$paramTokenPrefix${base64Url.encode(utf8.encode(payload))}';
}

/// Web decoder (GitHub Pages, static, all computation in the
/// recipient's browser). The page source lives in web/ in this repo;
/// a gh-pages branch mirrors it at the branch root for Pages hosting.
const webDecoderUrl = 'https://hellyw.github.io/flutter-image-obfuscator/';

/// Builds a web-decoder link. With [includeParams] the parameter
/// token rides in the `?p=` query (base64url payload, prefix
/// stripped) so the page pre-fills algorithm + key — the link then
/// contains the key in plain sight and must only go to people the
/// sender trusts. Without it, the recipient relies on the page's
/// auto-recognition or types the key themselves.
String buildWebDecoderLink({
  required ProcessMode mode,
  required ObfuscationAlgorithm algorithm,
  required int tomatoTimes,
  required double logisticKey,
  required String stringKey,
  bool includeParams = true,
}) {
  if (!includeParams) return webDecoderUrl;
  final token = encodeParamToken(
    mode: mode,
    algorithm: algorithm,
    tomatoTimes: tomatoTimes,
    logisticKey: logisticKey,
    stringKey: stringKey,
  );
  final payload = token.substring(paramTokenPrefix.length);
  return '$webDecoderUrl?p=${Uri.encodeQueryComponent(payload)}';
}

/// Parses a 口令 found anywhere in [text] (so a pasted chat message
/// containing the token works), or a web-decoder link carrying the
/// token in its `?p=` query. Returns null when there is no valid
/// token.
ParamPreset? decodeParamToken(String text) {
  var match = RegExp('${RegExp.escape(paramTokenPrefix)}([A-Za-z0-9_\\-=]+)')
      .firstMatch(text);
  match ??= RegExp(r'[?&#]p=([A-Za-z0-9_\-=%]+)').firstMatch(text);
  if (match == null) return null;
  try {
    var encoded = Uri.decodeQueryComponent(match.group(1)!);
    final inner = RegExp(
      '${RegExp.escape(paramTokenPrefix)}([A-Za-z0-9_\\-=]+)',
    ).firstMatch(encoded);
    if (inner != null) encoded = inner.group(1)!;
    // Tolerate stripped padding from chat apps.
    while (encoded.length % 4 != 0) {
      encoded += '=';
    }
    final decoded = jsonDecode(utf8.decode(base64Url.decode(encoded)));
    if (decoded is! Map) return null;
    final preset = ParamPreset(
      id: 'token',
      name: '口令参数',
      mode: ProcessMode.values.byName(decoded['m'] as String),
      algorithm: ObfuscationAlgorithm.values.byName(decoded['a'] as String),
      tomatoTimes: (decoded['t'] as num?)?.toInt() ?? 1,
      logisticKey: (decoded['l'] as num?)?.toDouble() ?? 0.666,
      stringKey: decoded['s'] as String? ?? '0.666',
    );
    preset.options.validateFor(preset.algorithm);
    return preset;
  } catch (_) {
    return null;
  }
}
