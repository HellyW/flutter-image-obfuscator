import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_obfuscator/main.dart';
import 'package:image_obfuscator/obfuscation/obfuscation.dart';
import 'package:image_obfuscator/pages/history_page.dart';
import 'package:image_obfuscator/services/history_store.dart';
import 'package:material_ui/material_ui.dart';

Uint8List _png(int r, int g, int b, {int width = 64, int height = 48}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return img.encodePng(image);
}

Future<HistoryEntry> _add(
  HistoryStore store, {
  String name = 'photo.png',
  ProcessMode mode = ProcessMode.encrypt,
  int seed = 0,
}) {
  return store.add(
    mode: mode,
    algorithm: ObfuscationAlgorithm.tomato,
    options: const ObfuscationOptions(tomatoTimes: 2),
    sourceName: name,
    sourceBytes: _png(200, seed, 30),
    resultBytes: _png(30, seed, 200),
    sourceWidth: 64,
    sourceHeight: 48,
    resultWidth: 64,
    resultHeight: 48,
  );
}

/// Lets real file IO complete inside a widget test, then pumps.
Future<void> _settleReal(WidgetTester tester) async {
  for (var i = 0; i < 14; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('history_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('HistoryStore', () {
    test('add, list newest first, read back, delete, clear', () async {
      final store = HistoryStore(rootOverride: tempDir);
      final first = await _add(store, name: 'a.png', seed: 1);
      final second = await _add(
        store,
        name: 'b.png',
        mode: ProcessMode.decrypt,
        seed: 2,
      );

      final entries = await store.list();
      expect(entries.map((e) => e.id), [second.id, first.id]);
      expect(entries.first.mode, ProcessMode.decrypt);
      expect(entries.first.keyLabel, '次数 ×2');
      expect(await store.readResult(second), isNotEmpty);
      expect(await store.readSource(second), isNotEmpty);
      expect(await (await store.thumbFileOf(second)).exists(), isTrue);

      // A fresh store over the same directory sees the same history.
      final reopened = HistoryStore(rootOverride: tempDir);
      expect((await reopened.list()).length, 2);

      await store.delete(first.id);
      expect((await store.list()).map((e) => e.id), [second.id]);

      await store.clear();
      expect(await store.list(), isEmpty);
      final historyDir = Directory('${tempDir.path}/history');
      final leftovers = await historyDir
          .list()
          .where((e) => !e.path.endsWith('index.json'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('entry-count cap evicts the oldest', () async {
      final store = HistoryStore(rootOverride: tempDir, maxEntries: 3);
      final added = <HistoryEntry>[];
      for (var i = 0; i < 5; i++) {
        added.add(await _add(store, name: 'p$i.png', seed: i));
      }
      final entries = await store.list();
      expect(entries.length, 3);
      expect(entries.map((e) => e.id), [added[4].id, added[3].id, added[2].id]);
      // Evicted files are gone from disk.
      final historyDir = Directory('${tempDir.path}/history');
      expect(
        await File('${historyDir.path}/${added[0].resultFile}').exists(),
        isFalse,
      );
    });

    test('byte cap evicts the oldest but keeps the newest', () async {
      final probe = HistoryStore(rootOverride: tempDir);
      final one = await _add(probe, seed: 7);
      final capped = HistoryStore(
        rootOverride: tempDir,
        maxBytes: one.totalBytes + 10,
      );
      final second = await _add(capped, seed: 8);
      final entries = await capped.list();
      expect(entries.map((e) => e.id), [second.id]);
    });

    test('corrupt index self-heals instead of crashing', () async {
      final store = HistoryStore(rootOverride: tempDir);
      await _add(store);
      final index = File('${tempDir.path}/history/index.json');
      await index.writeAsString('not json {{{');

      final reopened = HistoryStore(rootOverride: tempDir);
      expect(await reopened.list(), isEmpty);
      // Orphan files were swept; the store still works afterwards.
      await _add(reopened, name: 'after.png');
      expect((await reopened.list()).length, 1);
    });

    test('entries with missing files are dropped on load', () async {
      final store = HistoryStore(rootOverride: tempDir);
      final kept = await _add(store, name: 'kept.png', seed: 3);
      final lost = await _add(store, name: 'lost.png', seed: 4);
      await File('${tempDir.path}/history/${lost.resultFile}').delete();

      final reopened = HistoryStore(rootOverride: tempDir);
      final entries = await reopened.list();
      expect(entries.map((e) => e.id), [kept.id]);
    });
  });

  group('history UI', () {
    testWidgets('top-right history button responds immediately', (
      tester,
    ) async {
      // Point path_provider at the temp dir for the singleton store.
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => tempDir.path,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      const bridge = MethodChannel('com.hellyw.image_obfuscator/platform');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        bridge,
        (call) async => null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(bridge, null),
      );

      await tester.pumpWidget(const ImageObfuscatorApp());
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byIcon(Icons.history_rounded), findsOneWidget);

      // One tap + a short pump must already show the history page:
      // the tap is handled by Flutter, not the native glass view.
      await tester.tap(find.byIcon(Icons.history_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      // Page is already on screen; entries finish loading from disk.
      expect(find.text('历史记录'), findsOneWidget);
      await _settleReal(tester);
      expect(find.text('还没有历史记录'), findsOneWidget);
    });

    testWidgets('history grid opens detail and deletes the entry', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(393, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = HistoryStore(rootOverride: tempDir);
      // Real file IO + isolate thumbnail need the real async zone.
      await tester.runAsync(() => _add(store, name: 'shot.png', seed: 9));

      await tester.pumpWidget(
        MaterialApp(
          home: HistoryPage(store: store, onLoad: (_) async {}),
        ),
      );
      await _settleReal(tester);
      expect(find.text('小番茄'), findsOneWidget);
      expect(find.text('混淆'), findsWidgets);

      await tester.tap(find.text('小番茄'));
      await tester.pump(const Duration(milliseconds: 600));
      await _settleReal(tester);
      expect(find.text('载入舞台重新处理'), findsOneWidget);
      expect(find.text('存相册'), findsOneWidget);

      await tester.tap(find.text('删除'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('删除这条历史？'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      // Confirm button in the sheet (the chip behind also says 删除).
      await tester.tap(find.text('删除').last);
      await tester.pump(const Duration(milliseconds: 600));
      await _settleReal(tester);
      expect(find.text('还没有历史记录'), findsOneWidget);
      expect(await tester.runAsync(() => store.list()), isEmpty);
    });
  });
}
