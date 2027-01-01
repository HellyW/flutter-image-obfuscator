import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import '../obfuscation/obfuscation.dart';

/// One processed image kept in the local history cache.
class HistoryEntry {
  const HistoryEntry({
    required this.id,
    required this.createdAt,
    required this.mode,
    required this.algorithm,
    required this.tomatoTimes,
    required this.logisticKey,
    required this.stringKey,
    required this.sourceName,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.resultWidth,
    required this.resultHeight,
    required this.sourceFile,
    required this.resultFile,
    required this.thumbFile,
    required this.totalBytes,
    this.note,
  });

  final String id;
  final DateTime createdAt;
  final ProcessMode mode;
  final ObfuscationAlgorithm algorithm;
  final int tomatoTimes;
  final double logisticKey;
  final String stringKey;
  final String sourceName;
  final int sourceWidth;
  final int sourceHeight;
  final int resultWidth;
  final int resultHeight;

  /// File names (not paths) inside the history directory.
  final String sourceFile;
  final String resultFile;
  final String thumbFile;

  /// Combined size of source + result + thumbnail on disk.
  final int totalBytes;

  /// Display override for tools that are not a whole-image algorithm
  /// (e.g. 智能打码）; null for regular entries.
  final String? note;

  String get algorithmLabel => note ?? algorithm.displayName;

  String get keyLabel => switch (algorithm.keyKind) {
    KeyKind.none => '次数 ×$tomatoTimes',
    KeyKind.logisticDecimal => '密钥 $logisticKey',
    KeyKind.string => '密钥 $stringKey',
  };

  String get resultName {
    final base = sourceName.replaceAll(RegExp(r'\.[^.]+$'), '');
    final suffix = mode == ProcessMode.encrypt ? 'obfuscated' : 'restored';
    return '${base}_$suffix.png';
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'createdAt': createdAt.toIso8601String(),
    'mode': mode.name,
    'algorithm': algorithm.name,
    'tomatoTimes': tomatoTimes,
    'logisticKey': logisticKey,
    'stringKey': stringKey,
    'sourceName': sourceName,
    'sourceWidth': sourceWidth,
    'sourceHeight': sourceHeight,
    'resultWidth': resultWidth,
    'resultHeight': resultHeight,
    'sourceFile': sourceFile,
    'resultFile': resultFile,
    'thumbFile': thumbFile,
    'totalBytes': totalBytes,
    'note': note,
  };

  static HistoryEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    try {
      final mode = ProcessMode.values.byName(raw['mode'] as String);
      final algorithm = ObfuscationAlgorithm.values.byName(
        raw['algorithm'] as String,
      );
      return HistoryEntry(
        id: raw['id'] as String,
        createdAt: DateTime.parse(raw['createdAt'] as String),
        mode: mode,
        algorithm: algorithm,
        tomatoTimes: (raw['tomatoTimes'] as num?)?.toInt() ?? 1,
        logisticKey: (raw['logisticKey'] as num?)?.toDouble() ?? 0.666,
        stringKey: raw['stringKey'] as String? ?? '0.666',
        sourceName: raw['sourceName'] as String? ?? 'image',
        sourceWidth: (raw['sourceWidth'] as num?)?.toInt() ?? 0,
        sourceHeight: (raw['sourceHeight'] as num?)?.toInt() ?? 0,
        resultWidth: (raw['resultWidth'] as num?)?.toInt() ?? 0,
        resultHeight: (raw['resultHeight'] as num?)?.toInt() ?? 0,
        sourceFile: raw['sourceFile'] as String,
        resultFile: raw['resultFile'] as String,
        thumbFile: raw['thumbFile'] as String,
        totalBytes: (raw['totalBytes'] as num?)?.toInt() ?? 0,
        note: raw['note'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Local-only history cache: every successful in-app process is kept
/// under `<app documents>/history/` as source + result PNG +
/// thumbnail files with a JSON index. Nothing leaves the device.
///
/// Capacity is dual-limited ([maxEntries] and [maxBytes]); the oldest
/// entries are evicted first. A corrupt index or missing files
/// self-heal on load instead of crashing. All mutations are serialised
/// through one future chain so batch writes cannot race the index.
class HistoryStore {
  HistoryStore({
    Directory? rootOverride,
    this.maxEntries = 100,
    this.maxBytes = 200 * 1024 * 1024,
    // The public parameter name differs from the private field.
    // ignore: prefer_initializing_formals
  }) : _rootOverride = rootOverride;

  static final HistoryStore instance = HistoryStore();

  final Directory? _rootOverride;
  final int maxEntries;
  final int maxBytes;

  Directory? _root;
  List<HistoryEntry>? _entries;
  Future<void> _queue = Future<void>.value();
  int _sequence = 0;

  Future<Directory> _dir() async {
    final cached = _root;
    if (cached != null) return cached;
    final base = _rootOverride ?? await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/history');
    await dir.create(recursive: true);
    return _root = dir;
  }

  File _fileIn(Directory dir, String name) => File('${dir.path}/$name');

  /// Runs [op] after every previously queued mutation.
  Future<T> _serialised<T>(Future<T> Function() op) {
    final result = _queue.then((_) => op());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Newest first. Loads (and self-heals) on first call.
  Future<List<HistoryEntry>> list() => _serialised(_load);

  Future<List<HistoryEntry>> _load() async {
    final cached = _entries;
    if (cached != null) return List.unmodifiable(cached);
    final dir = await _dir();
    var entries = <HistoryEntry>[];
    final indexFile = _fileIn(dir, 'index.json');
    var dirty = false;
    try {
      if (await indexFile.exists()) {
        final decoded = jsonDecode(await indexFile.readAsString());
        if (decoded is List) {
          entries = [for (final raw in decoded) ?HistoryEntry.fromJson(raw)];
          dirty = entries.length != decoded.length;
        } else {
          dirty = true;
        }
      }
    } catch (_) {
      // Corrupt index: start clean rather than crash; orphan files
      // are swept below.
      entries = [];
      dirty = true;
    }
    // Drop entries whose files vanished (partial deletes, manual
    // cleanup), then sweep files no entry references.
    final kept = <HistoryEntry>[];
    for (final entry in entries) {
      final ok =
          await _fileIn(dir, entry.sourceFile).exists() &&
          await _fileIn(dir, entry.resultFile).exists();
      if (ok) {
        kept.add(entry);
      } else {
        dirty = true;
        await _deleteFiles(dir, entry);
      }
    }
    kept.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final referenced = {
      'index.json',
      for (final e in kept) ...[e.sourceFile, e.resultFile, e.thumbFile],
    };
    await for (final entity in dir.list()) {
      if (entity is File &&
          !referenced.contains(entity.uri.pathSegments.last)) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
    _entries = kept;
    if (dirty) await _writeIndex(dir, kept);
    return List.unmodifiable(kept);
  }

  Future<void> _writeIndex(Directory dir, List<HistoryEntry> entries) async {
    final tmp = _fileIn(dir, 'index.json.tmp');
    await tmp.writeAsString(
      jsonEncode([for (final e in entries) e.toJson()]),
      flush: true,
    );
    await tmp.rename(_fileIn(dir, 'index.json').path);
  }

  Future<void> _deleteFiles(Directory dir, HistoryEntry entry) async {
    for (final name in {entry.sourceFile, entry.resultFile, entry.thumbFile}) {
      try {
        await _fileIn(dir, name).delete();
      } catch (_) {}
    }
  }

  /// Records one successful process. Safe to fire-and-forget: writes
  /// are serialised and failures are swallowed by the caller.
  Future<HistoryEntry> add({
    required ProcessMode mode,
    required ObfuscationAlgorithm algorithm,
    required ObfuscationOptions options,
    required String sourceName,
    required Uint8List sourceBytes,
    required Uint8List resultBytes,
    required int sourceWidth,
    required int sourceHeight,
    required int resultWidth,
    required int resultHeight,
    String? note,
  }) {
    return _serialised(() async {
      final dir = await _dir();
      final entries = [...await _load()];
      final now = DateTime.now();
      final id =
          '${now.microsecondsSinceEpoch.toRadixString(36)}'
          '${(_sequence++).toRadixString(36)}';
      final sourceFile = '${id}_src.bin';
      final resultFile = '${id}_out.png';
      var thumbFile = '${id}_thumb.jpg';
      await _fileIn(dir, sourceFile).writeAsBytes(sourceBytes, flush: true);
      await _fileIn(dir, resultFile).writeAsBytes(resultBytes, flush: true);
      final thumb = await compute(_makeThumbnail, resultBytes);
      if (thumb != null) {
        await _fileIn(dir, thumbFile).writeAsBytes(thumb, flush: true);
      } else {
        thumbFile = resultFile;
      }
      final entry = HistoryEntry(
        id: id,
        createdAt: now,
        mode: mode,
        algorithm: algorithm,
        tomatoTimes: options.tomatoTimes,
        logisticKey: options.logisticKey,
        stringKey: options.stringKey,
        sourceName: sourceName,
        sourceWidth: sourceWidth,
        sourceHeight: sourceHeight,
        resultWidth: resultWidth,
        resultHeight: resultHeight,
        sourceFile: sourceFile,
        resultFile: resultFile,
        thumbFile: thumbFile,
        totalBytes:
            sourceBytes.length + resultBytes.length + (thumb?.length ?? 0),
        note: note,
      );
      entries.insert(0, entry);
      // Dual capacity limit: evict oldest first. A single entry larger
      // than the byte cap is kept (it is the newest work).
      var total = entries.fold<int>(0, (sum, e) => sum + e.totalBytes);
      while (entries.length > 1 &&
          (entries.length > maxEntries || total > maxBytes)) {
        final evicted = entries.removeLast();
        total -= evicted.totalBytes;
        await _deleteFiles(dir, evicted);
      }
      _entries = entries;
      await _writeIndex(dir, entries);
      return entry;
    });
  }

  Future<void> delete(String id) {
    return _serialised(() async {
      final dir = await _dir();
      final entries = [...await _load()];
      final index = entries.indexWhere((e) => e.id == id);
      if (index < 0) return;
      final removed = entries.removeAt(index);
      await _deleteFiles(dir, removed);
      _entries = entries;
      await _writeIndex(dir, entries);
    });
  }

  Future<void> clear() {
    return _serialised(() async {
      final dir = await _dir();
      for (final entry in await _load()) {
        await _deleteFiles(dir, entry);
      }
      _entries = [];
      await _writeIndex(dir, const []);
    });
  }

  Future<Uint8List> readSource(HistoryEntry entry) async =>
      _fileIn(await _dir(), entry.sourceFile).readAsBytes();

  Future<Uint8List> readResult(HistoryEntry entry) async =>
      _fileIn(await _dir(), entry.resultFile).readAsBytes();

  /// Thumbnail file for grid display (falls back to the result file).
  Future<File> thumbFileOf(HistoryEntry entry) async =>
      _fileIn(await _dir(), entry.thumbFile);
}

/// Downscaled JPEG thumbnail, generated off the UI isolate. Returns
/// null when the result cannot be decoded (caller reuses the PNG).
Uint8List? _makeThumbnail(Uint8List pngBytes) {
  try {
    final decoded = img.decodeImage(pngBytes);
    if (decoded == null) return null;
    final resized = decoded.width > 360
        ? img.copyResize(decoded, width: 360)
        : decoded;
    return img.encodeJpg(resized, quality: 82);
  } catch (_) {
    return null;
  }
}
