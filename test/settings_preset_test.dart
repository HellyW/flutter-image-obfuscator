import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_obfuscator/obfuscation/obfuscation.dart';
import 'package:image_obfuscator/services/param_preset.dart';
import 'package:image_obfuscator/services/settings_store.dart';

void main() {
  group('settings store', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('settings_test');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('last-used params survive a reopen', () async {
      final store = SettingsStore(rootOverride: dir);
      await store.saveLastUsed(
        const LastUsedParams(
          mode: ProcessMode.decrypt,
          algorithm: ObfuscationAlgorithm.perPixel,
          tomatoTimes: 3,
          logisticKeyText: '0.114514',
          stringKey: 'my key',
        ),
      );
      final reopened = SettingsStore(rootOverride: dir);
      final last = await reopened.lastUsed();
      expect(last, isNotNull);
      expect(last!.mode, ProcessMode.decrypt);
      expect(last.algorithm, ObfuscationAlgorithm.perPixel);
      expect(last.tomatoTimes, 3);
      expect(last.logisticKeyText, '0.114514');
      expect(last.stringKey, 'my key');
    });

    test('presets add, list and delete', () async {
      final store = SettingsStore(rootOverride: dir);
      expect(await store.presets(), isEmpty);
      final saved = await store.addPreset(
        name: '我的预设',
        params: const ParamPreset(
          id: 'tmp',
          name: '',
          mode: ProcessMode.encrypt,
          algorithm: ObfuscationAlgorithm.rowPixel,
          tomatoTimes: 1,
          logisticKey: 0.666,
          stringKey: 'abc',
        ),
      );
      final reopened = SettingsStore(rootOverride: dir);
      final presets = await reopened.presets();
      expect(presets, hasLength(1));
      expect(presets.single.name, '我的预设');
      expect(presets.single.stringKey, 'abc');
      await reopened.deletePreset(saved.id);
      expect(await SettingsStore(rootOverride: dir).presets(), isEmpty);
    });

    test('corrupt settings file falls back to defaults', () async {
      await File('${dir.path}/settings.json').writeAsString('not json{{{');
      final store = SettingsStore(rootOverride: dir);
      expect(await store.lastUsed(), isNull);
      expect(await store.presets(), isEmpty);
    });
  });

  group('param token', () {
    test('round-trips, including special characters in the key', () {
      final token = encodeParamToken(
        mode: ProcessMode.decrypt,
        algorithm: ObfuscationAlgorithm.perPixel,
        tomatoTimes: 1,
        logisticKey: 0.666,
        stringKey: '密钥 with spaces & symbols!',
      );
      final parsed = decodeParamToken('看这张图，参数是 $token 记得无损发');
      expect(parsed, isNotNull);
      expect(parsed!.mode, ProcessMode.decrypt);
      expect(parsed.algorithm, ObfuscationAlgorithm.perPixel);
      expect(parsed.stringKey, '密钥 with spaces & symbols!');
    });

    test('web decoder link round-trips through ?p=', () {
      final link = buildWebDecoderLink(
        mode: ProcessMode.decrypt,
        algorithm: ObfuscationAlgorithm.picEncryptRowColumn,
        tomatoTimes: 1,
        logisticKey: 0.114514,
        stringKey: '0.666',
      );
      expect(link, startsWith('$webDecoderUrl?p='));
      expect(link, isNot(contains(paramTokenPrefix)));
      final parsed = decodeParamToken('打开这个链接还原：$link');
      expect(parsed, isNotNull);
      expect(parsed!.mode, ProcessMode.decrypt);
      expect(parsed.algorithm, ObfuscationAlgorithm.picEncryptRowColumn);
      expect(parsed.logisticKey, 0.114514);
    });

    test('web decoder link without params is the bare URL', () {
      final link = buildWebDecoderLink(
        mode: ProcessMode.decrypt,
        algorithm: ObfuscationAlgorithm.robust,
        tomatoTimes: 1,
        logisticKey: 0.666,
        stringKey: 'secret',
        includeParams: false,
      );
      expect(link, webDecoderUrl);
      expect(link, isNot(contains('secret')));
      expect(decodeParamToken(link), isNull);
    });

    test('invalid text returns null', () {
      expect(decodeParamToken('hello'), isNull);
      expect(decodeParamToken('IMGOBF1:not-base64!!'), isNull);
      expect(decodeParamToken('IMGOBF1:aGVsbG8='), isNull);
    });
  });
}
