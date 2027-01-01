import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';

import '../obfuscation/obfuscation.dart';
import '../services/history_store.dart';
import '../services/param_preset.dart';
import '../services/settings_store.dart';
import '../services/platform_bridge.dart';
import '../services/processor.dart';
import '../theme/app_theme.dart';
import '../widgets/about_sheet.dart';
import '../widgets/algorithm_preview.dart';
import '../widgets/compare_slider.dart';
import '../widgets/glass.dart';
import '../widgets/pixel_morph.dart';
import '../widgets/qr_code_view.dart';
import 'history_page.dart';
import 'playground_page.dart';
import 'redact_page.dart';

enum _ItemStatus { idle, processing, done, error }

enum _Source { album, files, screenshot, clipboard, clear }

class _Item {
  _Item({required this.name, required this.sourceBytes});

  final String name;
  final Uint8List sourceBytes;
  int? sourceWidth;
  int? sourceHeight;

  Uint8List? resultBytes;
  int? resultWidth;
  int? resultHeight;
  String? resultSignature;
  _ItemStatus status = _ItemStatus.idle;

  /// Auto-recognition candidates for this item, best first.
  List<RecognisedCandidate>? candidates;
  int candidateIndex = 0;
  bool candidatesReliable = true;

  /// The algorithm/options that actually produced [resultBytes]
  /// (in auto mode this is the chosen candidate, not the card UI).
  ObfuscationAlgorithm? appliedAlgorithm;
  ObfuscationOptions? appliedOptions;
  String? errorMessage;

  bool get hasResult => resultBytes != null;

  String outputName(ProcessMode mode) {
    final base = name.replaceAll(RegExp(r'\.[^.]+$'), '');
    final suffix = mode == ProcessMode.encrypt ? 'obfuscated' : 'restored';
    return '${base}_$suffix.png';
  }
}

/// Single-screen flow, kept deliberately spare: mode capsule, image
/// stage (tap to pick), one compact algorithm + key row, floating
/// glass action bar. Everything explanatory lives in the about sheet.
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  ProcessMode _mode = ProcessMode.encrypt;
  ObfuscationAlgorithm _algorithm = ObfuscationAlgorithm.tomato;

  /// Decrypt-only: trial every common parameter set and pick the
  /// most natural result (see recognizer.dart).
  bool _autoRecognize = false;
  bool _recognising = false;
  List<ParamPreset> _userPresets = [];
  Timer? _saveTimer;
  int _tomatoTimes = 1;
  final _logisticKeyController = TextEditingController(text: '0.666');
  final _stringKeyController = TextEditingController(text: '0.666');
  String? _keyError;

  final List<_Item> _items = [];
  int _selected = 0;
  bool _showOriginal = false;
  bool _busy = false;
  int _busyDone = 0;
  int _busyTotal = 0;

  // Pixel-morph animation state (selected item only; the rest of a
  // batch reports through the progress bar / thumbnails).
  bool _animating = false;
  _Item? _animItem;
  ui.Image? _animSource;
  ui.Image? _animResult;
  DateTime? _animStartedAt;
  Completer<void>? _animDone;

  _Item? get _current =>
      _items.isEmpty ? null : _items[_selected.clamp(0, _items.length - 1)];

  @override
  void initState() {
    super.initState();
    PlatformBridge.onEntry(_applyEntry);
    unawaited(_restoreSettings());
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final entry = await PlatformBridge.initialEntry();
      if (entry != null && mounted) _applyEntry(entry);
    });
  }

  /// External entry: share-sheet images, an app shortcut or the
  /// imageobfuscator:// URL scheme. Preloads and waits for one tap.
  Future<void> _applyEntry(ExternalEntry entry) async {
    if (!mounted) return;
    if (entry.mode == 'encrypt' || entry.mode == 'decrypt') {
      setState(() {
        _mode = entry.mode == 'encrypt'
            ? ProcessMode.encrypt
            : ProcessMode.decrypt;
      });
    }
    if (entry.images.isNotEmpty) {
      await _addItems([
        for (final image in entry.images)
          (name: image.name, bytes: image.bytes),
      ]);
    }
    if (entry.entry == 'latestScreenshot') {
      await _loadLatestScreenshot();
    } else if (entry.entry == 'clipboard') {
      await _loadClipboardImage();
    }
  }

  Future<void> _loadLatestScreenshot() async {
    try {
      final image = await PlatformBridge.latestScreenshot();
      if (image == null) {
        _showMessage('没有找到截屏，请先截屏，或改用相册/文件选图');
        return;
      }
      await _addItems([(name: image.name, bytes: image.bytes)]);
      _showMessage('已载入最新截屏，选好算法后一键处理');
    } on PlatformException catch (e) {
      _showMessage(
        e.code == 'PERMISSION_DENIED'
            ? '没有相册权限，无法读取最新截屏；请在系统设置中允许，或改用选图'
            : '读取最新截屏失败：${e.message ?? e.code}',
      );
    } catch (e) {
      _showMessage('读取最新截屏失败：$e');
    }
  }

  Future<void> _loadClipboardImage() async {
    try {
      final image = await PlatformBridge.clipboardImage();
      if (image == null) {
        _showMessage('剪贴板里没有图片，请先拷贝一张图片');
        return;
      }
      await _addItems([(name: image.name, bytes: image.bytes)]);
      _showMessage('已载入剪贴板图片，选好算法后一键处理');
    } catch (e) {
      _showMessage('读取剪贴板失败：$e');
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _logisticKeyController.dispose();
    _stringKeyController.dispose();
    _animSource?.dispose();
    _animResult?.dispose();
    super.dispose();
  }

  bool get _autoActive => _autoRecognize && _mode == ProcessMode.decrypt;

  String get _signature => _autoActive
      ? 'auto|decrypt'
      : '${_mode.name}|${_algorithm.name}|$_tomatoTimes|'
            '${_logisticKeyController.text.trim()}|${_stringKeyController.text}';

  /// Restores last-used parameters and user presets from local
  /// storage. Failures (e.g. no platform channel in tests) keep
  /// the defaults.
  Future<void> _restoreSettings() async {
    try {
      final last = await SettingsStore.instance.lastUsed();
      final presets = await SettingsStore.instance.presets();
      if (!mounted) return;
      setState(() {
        _userPresets = presets;
        if (last != null && _items.isEmpty) {
          _mode = last.mode;
          _algorithm = last.algorithm;
          _tomatoTimes = last.tomatoTimes.clamp(1, 99);
          _logisticKeyController.text = last.logisticKeyText;
          _stringKeyController.text = last.stringKey;
        }
      });
    } catch (_) {
      // Defaults stay.
    }
  }

  /// Persists the current parameters as last-used, debounced so
  /// key typing does not write on every character.
  void _persistLastUsed() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(
        SettingsStore.instance
            .saveLastUsed(
              LastUsedParams(
                mode: _mode,
                algorithm: _algorithm,
                tomatoTimes: _tomatoTimes,
                logisticKeyText: _logisticKeyController.text,
                stringKey: _stringKeyController.text,
              ),
            )
            .then<void>((_) {}, onError: (_) {}),
      );
    });
  }

  bool _isStale(_Item item) =>
      item.hasResult && item.resultSignature != _signature;

  // -------------------------------------------------------------- picking

  Future<void> _addItems(List<({String name, Uint8List bytes})> picked) async {
    if (picked.isEmpty) return;
    final wasEmpty = _items.isEmpty;
    final newItems = [
      for (final p in picked) _Item(name: p.name, sourceBytes: p.bytes),
    ];
    setState(() {
      _items.addAll(newItems);
      if (wasEmpty) _selected = 0;
      _showOriginal = false;
    });
    for (final item in newItems) {
      try {
        final codec = await ui.instantiateImageCodec(item.sourceBytes);
        final frame = await codec.getNextFrame();
        if (!mounted) return;
        setState(() {
          item.sourceWidth = frame.image.width;
          item.sourceHeight = frame.image.height;
        });
        frame.image.dispose();
        codec.dispose();
      } catch (_) {
        // Dimensions are cosmetic; decoding errors surface on process.
      }
    }
  }

  Future<void> _pickFromAlbum() async {
    try {
      final files = await ImagePicker().pickMultiImage();
      final picked = <({String name, Uint8List bytes})>[];
      for (final file in files) {
        picked.add((name: file.name, bytes: await file.readAsBytes()));
      }
      await _addItems(picked);
    } catch (e) {
      _showMessage('打开相册失败：$e');
    }
  }

  Future<void> _pickFromFiles() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const [
          'png',
          'jpg',
          'jpeg',
          'webp',
          'bmp',
          'gif',
          'tif',
          'tiff',
        ],
      );
      final picked = <({String name, Uint8List bytes})>[];
      for (final file in files) {
        picked.add((name: file.name, bytes: await file.readAsBytes()));
      }
      await _addItems(picked);
    } catch (e) {
      _showMessage('打开文件选择器失败：$e');
    }
  }

  // ------------------------------------------------------------ processing

  ObfuscationOptions? _readOptions() {
    switch (_algorithm.keyKind) {
      case KeyKind.none:
        setState(() => _keyError = null);
        return ObfuscationOptions(tomatoTimes: _tomatoTimes);
      case KeyKind.logisticDecimal:
        final value = double.tryParse(_logisticKeyController.text.trim());
        if (value == null || value <= 0 || value >= 1) {
          setState(() => _keyError = '密钥必须是 0 和 1 之间的小数，例如 0.666');
          return null;
        }
        setState(() => _keyError = null);
        return ObfuscationOptions(logisticKey: value);
      case KeyKind.string:
        setState(() => _keyError = null);
        return ObfuscationOptions(stringKey: _stringKeyController.text);
    }
  }

  Future<ui.Image?> _decodeStageImage(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 720);
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    } catch (_) {
      return null;
    }
  }

  /// Starts the tile morph for [item] in parallel with processing.
  /// Returns false when the animation should not run (reduce motion
  /// or an undecodable preview).
  Future<bool> _startMorph(_Item item) async {
    if (MediaQuery.disableAnimationsOf(context)) return false;
    final source = await _decodeStageImage(item.sourceBytes);
    if (source == null || !mounted) {
      source?.dispose();
      return false;
    }
    _animSource?.dispose();
    _animResult?.dispose();
    setState(() {
      _animating = true;
      _animItem = item;
      _animSource = source;
      _animResult = null;
      _animStartedAt = DateTime.now();
      _animDone = Completer<void>();
      _showOriginal = false;
    });
    return true;
  }

  /// Hands the finished result to the morph; it settles the tiles onto
  /// it. A minimum on-stage time keeps fast results from flashing by.
  Future<void> _settleMorph(Uint8List resultBytes) async {
    final started = _animStartedAt;
    if (started != null) {
      final elapsed = DateTime.now().difference(started);
      const minimum = Duration(milliseconds: 1050);
      if (elapsed < minimum) await Future<void>.delayed(minimum - elapsed);
    }
    final image = await _decodeStageImage(resultBytes);
    if (!mounted || !_animating) {
      image?.dispose();
      _completeMorph();
      return;
    }
    if (image == null) {
      _endMorph();
      return;
    }
    setState(() => _animResult = image);
    await _animDone?.future;
  }

  void _completeMorph() {
    final done = _animDone;
    if (done != null && !done.isCompleted) done.complete();
  }

  void _onMorphSettled() {
    _completeMorph();
    _endMorph();
  }

  void _endMorph() {
    if (!mounted) return;
    final source = _animSource;
    final result = _animResult;
    setState(() {
      _animating = false;
      _animItem = null;
      _animSource = null;
      _animResult = null;
      _animStartedAt = null;
    });
    // Dispose after the painter has left the tree.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      source?.dispose();
      result?.dispose();
    });
  }

  /// Parameters the user actually uses (presets + recent history),
  /// fed into auto-recognition ahead of the generic defaults.
  Future<List<(ObfuscationAlgorithm, int, double, String)>>
  _userParams() async {
    final seen = <String>{};
    final result = <(ObfuscationAlgorithm, int, double, String)>[];
    void add(
      ObfuscationAlgorithm algorithm,
      int times,
      double logistic,
      String string,
    ) {
      final key = '${algorithm.name}|$times|$logistic|$string';
      if (seen.add(key)) result.add((algorithm, times, logistic, string));
    }

    for (final preset in _userPresets) {
      add(
        preset.algorithm,
        preset.tomatoTimes,
        preset.logisticKey,
        preset.stringKey,
      );
    }
    try {
      for (final entry in await HistoryStore.instance.list()) {
        add(
          entry.algorithm,
          entry.tomatoTimes,
          entry.logisticKey,
          entry.stringKey,
        );
        if (result.length >= 8) break;
      }
    } catch (_) {
      // History unavailable: defaults still apply.
    }
    return result;
  }

  /// Processes [item] with recognition candidate [index], records
  /// history with the candidate's real parameters.
  Future<bool> _applyCandidate(_Item item, int index) async {
    final candidates = item.candidates;
    if (candidates == null || index >= candidates.length) return false;
    final candidate = candidates[index];
    setState(() {
      item.candidateIndex = index;
      item.status = _ItemStatus.processing;
      item.errorMessage = null;
    });
    try {
      final result = await processInIsolate(
        ProcessRequest(
          sourceBytes: item.sourceBytes,
          algorithm: candidate.algorithm,
          mode: ProcessMode.decrypt,
          tomatoTimes: candidate.tomatoTimes,
          logisticKey: candidate.logisticKey,
          stringKey: candidate.stringKey,
        ),
      );
      if (!mounted) return false;
      setState(() {
        item.resultBytes = result.pngBytes;
        item.resultWidth = result.resultWidth;
        item.resultHeight = result.resultHeight;
        item.sourceWidth = result.sourceWidth;
        item.sourceHeight = result.sourceHeight;
        item.resultSignature = _signature;
        item.appliedAlgorithm = candidate.algorithm;
        item.appliedOptions = candidate.options;
        item.status = _ItemStatus.done;
      });
      unawaited(
        HistoryStore.instance
            .add(
              mode: ProcessMode.decrypt,
              algorithm: candidate.algorithm,
              options: candidate.options,
              sourceName: item.name,
              sourceBytes: item.sourceBytes,
              resultBytes: result.pngBytes,
              sourceWidth: result.sourceWidth,
              sourceHeight: result.sourceHeight,
              resultWidth: result.resultWidth,
              resultHeight: result.resultHeight,
            )
            .then<void>((_) {}, onError: (_) {}),
      );
      return true;
    } catch (e) {
      if (!mounted) return false;
      setState(() {
        item.status = _ItemStatus.error;
        item.errorMessage = e is FormatException ? e.message : '$e';
      });
      return false;
    }
  }

  /// Auto-recognition flow: recognise each item, apply the best
  /// candidate; the candidate strip lets the user switch afterwards.
  Future<void> _processAuto() async {
    final morphItem = _current;
    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _recognising = true;
      _busyDone = 0;
      _busyTotal = _items.length;
    });
    final morphing = morphItem != null && await _startMorph(morphItem);
    final extra = await _userParams();
    var failures = 0;
    for (final item in _items) {
      if (!mounted) return;
      setState(() {
        item.status = _ItemStatus.processing;
        item.errorMessage = null;
      });
      try {
        final recognised = await recogniseInIsolate(
          item.sourceBytes,
          extra: extra,
        );
        if (!mounted) return;
        setState(() {
          item.candidates = recognised.candidates;
          item.candidatesReliable = recognised.reliable;
          item.candidateIndex = 0;
          _recognising = false;
        });
        final ok = await _applyCandidate(item, 0);
        if (!ok) failures++;
        if (morphing && identical(item, morphItem) && item.hasResult) {
          HapticFeedback.lightImpact();
          await _settleMorph(item.resultBytes!);
        }
      } catch (e) {
        failures++;
        if (!mounted) return;
        setState(() {
          item.status = _ItemStatus.error;
          item.errorMessage = e is FormatException ? e.message : '$e';
          _recognising = false;
        });
        if (morphing && identical(item, morphItem)) {
          _completeMorph();
          _endMorph();
        }
      }
      if (!mounted) return;
      setState(() => _busyDone++);
    }
    if (!mounted) return;
    if (_animating) _endMorph();
    setState(() {
      _busy = false;
      _recognising = false;
    });
    final current = _current;
    if (failures > 0) {
      _showMessage('$failures 张处理失败，详情见图片下方');
    } else if (current != null && !current.candidatesReliable) {
      _showMessage('没找到明显匹配：参数可能不在候选集，或图片已被压缩');
    }
  }

  Future<void> _processAll() async {
    if (_items.isEmpty || _busy) return;
    if (_autoActive) {
      await _processAuto();
      return;
    }
    final options = _readOptions();
    if (options == null) return;
    final signature = _signature;
    final morphItem = _current;
    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _busyDone = 0;
      _busyTotal = _items.length;
    });
    final morphing = morphItem != null && await _startMorph(morphItem);
    var failures = 0;
    for (final item in _items) {
      if (!mounted) return;
      setState(() {
        item.status = _ItemStatus.processing;
        item.errorMessage = null;
      });
      try {
        final result = await processInIsolate(
          ProcessRequest(
            sourceBytes: item.sourceBytes,
            algorithm: _algorithm,
            mode: _mode,
            tomatoTimes: options.tomatoTimes,
            logisticKey: options.logisticKey,
            stringKey: options.stringKey,
          ),
        );
        if (!mounted) return;
        setState(() {
          item.resultBytes = result.pngBytes;
          item.resultWidth = result.resultWidth;
          item.resultHeight = result.resultHeight;
          item.sourceWidth = result.sourceWidth;
          item.sourceHeight = result.sourceHeight;
          item.resultSignature = signature;
          item.appliedAlgorithm = _algorithm;
          item.appliedOptions = options;
          item.status = _ItemStatus.done;
        });
        // Local history cache, fire-and-forget: writes are serialised
        // inside the store and must not delay the morph or the batch.
        unawaited(
          HistoryStore.instance
              .add(
                mode: _mode,
                algorithm: _algorithm,
                options: options,
                sourceName: item.name,
                sourceBytes: item.sourceBytes,
                resultBytes: result.pngBytes,
                sourceWidth: result.sourceWidth,
                sourceHeight: result.sourceHeight,
                resultWidth: result.resultWidth,
                resultHeight: result.resultHeight,
              )
              .then<void>((_) {}, onError: (_) {}),
        );
        if (morphing && identical(item, morphItem)) {
          HapticFeedback.lightImpact();
          await _settleMorph(result.pngBytes);
        }
      } catch (e) {
        failures++;
        if (!mounted) return;
        setState(() {
          item.status = _ItemStatus.error;
          item.errorMessage = e is FormatException ? e.message : '$e';
        });
        if (morphing && identical(item, morphItem)) {
          _completeMorph();
          _endMorph();
        }
      }
      if (!mounted) return;
      setState(() => _busyDone++);
    }
    if (!mounted) return;
    if (_animating) _endMorph();
    setState(() => _busy = false);
    if (failures > 0) {
      _showMessage('$failures 张处理失败，详情见图片下方');
    }
  }

  // --------------------------------------------------------------- actions

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _saveToAlbum(_Item item) async {
    final bytes = item.resultBytes;
    if (bytes == null) return;
    try {
      final name = item.outputName(_mode).replaceAll('.png', '');
      await Gal.putImageBytes(bytes, name: name);
      _showMessage('已保存到相册');
    } on GalException catch (e) {
      _showMessage('保存到相册失败：${e.type.message}');
    } catch (e) {
      _showMessage('保存到相册失败：$e');
    }
  }

  Future<void> _saveAllToAlbum() async {
    final done = _items.where((i) => i.hasResult && !_isStale(i)).toList();
    var ok = 0;
    for (final item in done) {
      try {
        await Gal.putImageBytes(
          item.resultBytes!,
          name: item.outputName(_mode).replaceAll('.png', ''),
        );
        ok++;
      } catch (_) {
        // Counted below.
      }
    }
    _showMessage('已保存 $ok / ${done.length} 张到相册');
  }

  Future<void> _shareItems(List<_Item> items) async {
    final done = items.where((i) => i.hasResult).toList();
    if (done.isEmpty) return;
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [
            for (final item in done)
              XFile.fromData(item.resultBytes!, mimeType: 'image/png'),
          ],
          fileNameOverrides: [for (final item in done) item.outputName(_mode)],
          text: _mode == ProcessMode.encrypt
              ? '混淆图（PNG，请以原图/文件方式无损发送，二次压缩将无法还原）'
              : '还原图',
        ),
      );
    } catch (e) {
      _showMessage('分享失败：$e');
    }
  }

  /// Web-decoder share sheet: link + QR code so the recipient can
  /// restore the image in a browser without installing the app.
  /// The link optionally carries the parameters (key included).
  Future<void> _showWebDecoderSheet(_Item item) async {
    HapticFeedback.lightImpact();
    final algorithm = item.appliedAlgorithm ?? _algorithm;
    final options = item.appliedOptions ?? _readOptions();
    if (options == null) return;
    var includeParams = true;
    await showGlassSheet<void>(
      context: context,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final link = buildWebDecoderLink(
              // The recipient always restores, whatever we just did.
              mode: ProcessMode.decrypt,
              algorithm: algorithm,
              tomatoTimes: options.tomatoTimes,
              logisticKey: options.logisticKey,
              stringKey: options.stringKey,
              includeParams: includeParams,
            );
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '网页解码链接',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: AppTokens.spaceSm),
                Text(
                  '对方不用装 App：打开链接选图，浏览器本地还原，图片不上传。'
                  '${includeParams ? '当前链接带参数（含密钥明文），只发给信任的人。' : '当前链接不带参数，对方靠自动识别或手动输密钥。'}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppColors.secondaryLabel(context),
                  ),
                ),
                const SizedBox(height: AppTokens.spaceLg),
                Center(child: QrCodeView(data: link)),
                const SizedBox(height: AppTokens.spaceMd),
                SelectableText(
                  link,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: AppTokens.spaceMd),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '链接带参数（含密钥）',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                    Switch(
                      value: includeParams,
                      onChanged: (value) =>
                          setSheetState(() => includeParams = value),
                    ),
                  ],
                ),
                const SizedBox(height: AppTokens.spaceMd),
                Row(
                  children: [
                    Expanded(
                      child: _actionChip(
                        context,
                        icon: Icons.content_copy_rounded,
                        label: '复制链接',
                        onTap: () async {
                          await Clipboard.setData(ClipboardData(text: link));
                          _showMessage(
                            includeParams
                                ? '链接已复制（含密钥明文）'
                                : '链接已复制',
                          );
                        },
                      ),
                    ),
                    const SizedBox(width: AppTokens.spaceSm),
                    Expanded(
                      child: _actionChip(
                        context,
                        icon: Icons.share_rounded,
                        label: '分享链接',
                        onTap: () async {
                          try {
                            await SharePlus.instance.share(
                              ShareParams(
                                text:
                                    '混淆图网页解码（打开链接选图，浏览器本地还原）：$link',
                              ),
                            );
                          } catch (e) {
                            _showMessage('分享失败：$e');
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _saveAsFile(_Item item) async {
    final bytes = item.resultBytes;
    if (bytes == null) return;
    try {
      final uri = await FilePicker.saveFile(
        dialogTitle: '另存为',
        fileName: item.outputName(_mode),
        bytes: bytes,
        mimeType: 'image/png',
      );
      if (uri != null) _showMessage('已另存为文件');
    } catch (e) {
      _showMessage('另存失败：$e');
    }
  }

  // ------------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final doneCount = _items.where((i) => i.hasResult && !_isStale(i)).length;
    final topInset = MediaQuery.paddingOf(context).top;
    return Scaffold(
      body: Stack(
        children: [
          const Positioned.fill(child: AmbientBackground()),
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: AppTokens.contentMaxWidth,
              ),
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  AppTokens.pageInset,
                  topInset + 82,
                  AppTokens.pageInset,
                  150,
                ),
                children: [
                  Entrance(index: 0, child: _stage(context)),
                  if (_items.length > 1) ...[
                    const SizedBox(height: AppTokens.spaceMd),
                    Entrance(index: 1, child: _thumbnailStrip(context)),
                  ],
                  if (_current?.candidates != null && _autoActive) ...[
                    const SizedBox(height: AppTokens.spaceLg),
                    Entrance(index: 2, child: _candidateStrip(context)),
                  ],
                  const SizedBox(height: AppTokens.spaceLg),
                  Entrance(index: 2, child: _algorithmCards(context)),
                  const SizedBox(height: AppTokens.spaceMd),
                  Entrance(index: 3, child: _keyRow(context)),
                  const SizedBox(height: AppTokens.spaceMd),
                  Entrance(index: 3, child: _playgroundRow(context)),
                  if (_keyError != null) ...[
                    const SizedBox(height: AppTokens.spaceSm),
                    Text(
                      _keyError!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  if (_current != null) ...[
                    const SizedBox(height: AppTokens.spaceLg),
                    Entrance(index: 4, child: _itemFooter(context, _current!)),
                  ],
                ],
              ),
            ),
          ),
          _topBar(context),
          _bottomBar(context, doneCount),
        ],
      ),
    );
  }

  // ---------------------------------------------------------- floating bars

  Widget _topBar(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    return Positioned(
      top: topInset + 10,
      left: 0,
      right: 0,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: AppTokens.contentMaxWidth,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(child: _modeCapsule(context)),
                const SizedBox(width: AppTokens.spaceMd),
                Pressable(
                  child: GlassSurface(
                    capsule: true,
                    onTap: _openHistory,
                    semanticLabel: '历史记录',
                    child: SizedBox(
                      width: 52,
                      height: 52,
                      child: Icon(
                        Icons.history_rounded,
                        size: 22,
                        color: AppColors.label(context),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _modeCapsule(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return GlassSurface(
      capsule: true,
      padding: const EdgeInsets.all(4),
      child: SizedBox(
        height: 44,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final segmentWidth = constraints.maxWidth / 2;
            return Stack(
              children: [
                AnimatedPositioned(
                  duration: reduceMotion
                      ? Duration.zero
                      : AppTokens.motionNormal,
                  curve: AppTokens.motionCurve,
                  left: _mode == ProcessMode.encrypt ? 0 : segmentWidth,
                  top: 0,
                  bottom: 0,
                  width: segmentWidth,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: AppTokens.accentGradient,
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: [
                        BoxShadow(
                          color: AppTokens.accent.withValues(alpha: 0.35),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                  ),
                ),
                Row(
                  children: [
                    _modeSegment(
                      context,
                      mode: ProcessMode.encrypt,
                      icon: Icons.blur_on_rounded,
                      label: '混淆生图',
                    ),
                    _modeSegment(
                      context,
                      mode: ProcessMode.decrypt,
                      icon: Icons.image_rounded,
                      label: '解密还原',
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _modeSegment(
    BuildContext context, {
    required ProcessMode mode,
    required IconData icon,
    required String label,
  }) {
    final selected = _mode == mode;
    final color = selected ? Colors.white : AppColors.secondaryLabel(context);
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _busy || selected
            ? null
            : () {
                HapticFeedback.selectionClick();
                setState(() {
                  _mode = mode;
                  _showOriginal = false;
                  if (mode == ProcessMode.encrypt) _autoRecognize = false;
                });
                _persistLastUsed();
              },
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bottomBar(BuildContext context, int doneCount) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final enabled = _items.isNotEmpty && !_busy;
    return Positioned(
      left: 0,
      right: 0,
      bottom: bottomInset + 12,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: AppTokens.contentMaxWidth,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: GlassSurface(
              radius: 30,
              padding: const EdgeInsets.all(10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_busy && _busyTotal > 1) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 2, 10, 10),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: _busyDone / _busyTotal,
                          minHeight: 5,
                        ),
                      ),
                    ),
                  ],
                  Row(
                    children: [
                      if (doneCount > 1) ...[
                        _barIconButton(
                          context,
                          icon: Icons.save_alt_rounded,
                          tooltip: '全部存相册',
                          onTap: _busy ? null : _saveAllToAlbum,
                        ),
                        const SizedBox(width: AppTokens.spaceSm),
                        _barIconButton(
                          context,
                          icon: Icons.share_rounded,
                          tooltip: '全部分享',
                          onTap: _busy
                              ? null
                              : () => _shareItems(
                                  _items
                                      .where((i) => i.hasResult && !_isStale(i))
                                      .toList(),
                                ),
                        ),
                        const SizedBox(width: AppTokens.spaceSm),
                      ],
                      Expanded(child: _primaryButton(context, enabled)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _barIconButton(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Pressable(
        enabled: onTap != null,
        child: GlassSurface(
          capsule: true,
          onTap: onTap,
          child: SizedBox(
            width: 52,
            height: 52,
            child: Icon(icon, size: 21, color: AppColors.label(context)),
          ),
        ),
      ),
    );
  }

  Widget _primaryButton(BuildContext context, bool enabled) {
    final encrypt = _mode == ProcessMode.encrypt;
    final label = _busy
        ? _recognising
              ? '自动识别中…'
              : '${encrypt ? '混淆中' : '解密中'}'
                    '${_busyTotal > 1 ? ' $_busyDone / $_busyTotal' : '…'}'
        : _items.isEmpty
        ? '先点图片选择'
        : encrypt
        ? '生成混淆图${_items.length > 1 ? ' · ${_items.length} 张' : ''}'
        : _autoActive
        ? '自动识别并还原${_items.length > 1 ? ' · ${_items.length} 张' : ''}'
        : '还原图片${_items.length > 1 ? ' · ${_items.length} 张' : ''}';
    return Pressable(
      enabled: enabled,
      child: GestureDetector(
        onTap: enabled ? _processAll : null,
        child: AnimatedContainer(
          duration: AppTokens.motionNormal,
          curve: AppTokens.motionCurve,
          height: 54,
          decoration: BoxDecoration(
            gradient: enabled || _busy
                ? AppTokens.accentGradient
                : LinearGradient(
                    colors: [
                      AppColors.secondaryLabel(context).withValues(alpha: 0.28),
                      AppColors.secondaryLabel(context).withValues(alpha: 0.22),
                    ],
                  ),
            borderRadius: BorderRadius.circular(999),
            boxShadow: enabled
                ? [
                    BoxShadow(
                      color: AppTokens.accent.withValues(alpha: 0.38),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ]
                : null,
          ),
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_busy)
                  const SizedBox(
                    width: 19,
                    height: 19,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: Colors.white,
                    ),
                  )
                else
                  Icon(
                    encrypt ? Icons.blur_on_rounded : Icons.lock_open_rounded,
                    size: 20,
                    color: enabled
                        ? Colors.white
                        : AppColors.secondaryLabel(context),
                  ),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w600,
                    color: enabled || _busy
                        ? Colors.white
                        : AppColors.secondaryLabel(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ----------------------------------------------------------------- stage

  Widget _stage(BuildContext context) {
    final item = _current;
    final aspect = item?.sourceWidth != null && item!.sourceHeight != null
        ? (item.sourceWidth! / item.sourceHeight!).clamp(0.72, 1.75)
        : 4 / 3;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Cap the stage height so the algorithm cards stay on the
        // first screen even on wide / tall windows.
        final maxHeight = 440.0;
        var width = constraints.maxWidth;
        var height = width / aspect;
        if (height > maxHeight) {
          height = maxHeight;
          width = height * aspect;
        }
        return Center(
          child: Container(
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: AppColors.surface(context),
              borderRadius: BorderRadius.circular(AppTokens.radiusStage),
              border: Border.all(color: AppColors.hairline(context)),
              boxShadow: AppColors.softShadow(context),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppTokens.radiusStage),
              child: item == null
                  ? _emptyStage(context)
                  : _itemStage(context, item),
            ),
          ),
        );
      },
    );
  }

  /// Empty stage: mosaic artwork, tap anywhere to choose a source.
  Widget _emptyStage(BuildContext context) {
    final encrypt = _mode == ProcessMode.encrypt;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _busy ? null : _showSourceSheet,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: _MosaicPainter(
              dark: AppColors.isDark(context),
              scrambled: encrypt,
            ),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Pressable(
                  child: GlassSurface(
                    capsule: true,
                    child: SizedBox(
                      width: 68,
                      height: 68,
                      child: Icon(
                        Icons.add_photo_alternate_rounded,
                        size: 31,
                        color: AppColors.label(context),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppTokens.spaceMd),
                GlassSurface(
                  capsule: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Text(
                    encrypt ? '点此选图，开始混淆' : '点此选混淆图，开始还原',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.label(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _itemStage(BuildContext context, _Item item) {
    final morphing = _animating && identical(_animItem, item);
    final stale = _isStale(item);
    final showResult = item.hasResult && !stale && !_showOriginal;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (morphing && _animSource != null)
          ColoredBox(
            color: AppColors.isDark(context)
                ? const Color(0xFF0B0E14)
                : const Color(0xFFE8EDF4),
            child: PixelMorphView(
              sourceImage: _animSource!,
              resultImage: _animResult,
              encrypt: _mode == ProcessMode.encrypt,
              onSettled: _onMorphSettled,
            ),
          )
        else
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _busy ? null : _showSourceSheet,
            child: Image.memory(
              showResult ? item.resultBytes! : item.sourceBytes,
              fit: BoxFit.cover,
              cacheWidth: 1080,
              errorBuilder: (context, error, stackTrace) => ColoredBox(
                color: AppColors.surfaceMuted(context),
                child: Icon(
                  Icons.broken_image_rounded,
                  size: 40,
                  color: AppColors.secondaryLabel(context),
                ),
              ),
            ),
          ),
        // Compare toggle once a fresh result exists.
        if (item.hasResult && !stale && !morphing)
          Positioned(
            top: 12,
            left: 12,
            child: GlassSurface(
              capsule: true,
              padding: const EdgeInsets.all(3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _compareSegment(context, '结果', !_showOriginal, () {
                    setState(() => _showOriginal = false);
                  }),
                  _compareSegment(context, '原图', _showOriginal, () {
                    setState(() => _showOriginal = true);
                  }),
                ],
              ),
            ),
          ),
        Positioned(
          right: 12,
          bottom: 12,
          child: IgnorePointer(
            child: GlassSurface(
              capsule: true,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    morphing
                        ? Icons.touch_app_rounded
                        : Icons.add_photo_alternate_rounded,
                    size: 15,
                    color: AppColors.label(context),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    morphing
                        ? '${_mode == ProcessMode.encrypt ? '混淆中' : '解密中'}… 点按跳过'
                        : '点此换图 / 追加',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.label(context),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (item.status == _ItemStatus.processing && !morphing)
          const ColoredBox(
            color: Color(0x59000000),
            child: Center(
              child: CircularProgressIndicator(color: Colors.white),
            ),
          ),
      ],
    );
  }

  Widget _compareSegment(
    BuildContext context,
    String label,
    bool selected,
    VoidCallback onTap,
  ) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: AnimatedContainer(
        duration: AppTokens.motionFast,
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
        decoration: BoxDecoration(
          gradient: selected ? AppTokens.accentGradient : null,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : AppColors.label(context),
          ),
        ),
      ),
    );
  }

  Widget _thumbnailStrip(BuildContext context) {
    return SizedBox(
      height: 58,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        itemCount: _items.length,
        separatorBuilder: (context, index) =>
            const SizedBox(width: AppTokens.spaceSm),
        itemBuilder: (context, index) {
          final item = _items[index];
          final selected = index == _selected;
          return GestureDetector(
            onTap: _busy
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    setState(() {
                      _selected = index;
                      _showOriginal = false;
                    });
                  },
            child: AnimatedContainer(
              duration: AppTokens.motionFast,
              width: 58,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: selected
                      ? AppTokens.accent
                      : AppColors.hairline(context),
                  width: selected ? 2.2 : 1,
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.memory(
                      item.hasResult && !_isStale(item)
                          ? item.resultBytes!
                          : item.sourceBytes,
                      fit: BoxFit.cover,
                      cacheWidth: 160,
                      errorBuilder: (context, error, stackTrace) => ColoredBox(
                        color: AppColors.surfaceMuted(context),
                        child: const Icon(Icons.broken_image_rounded, size: 20),
                      ),
                    ),
                    if (item.status == _ItemStatus.processing)
                      const ColoredBox(
                        color: Color(0x66000000),
                        child: Center(
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      )
                    else if (item.status == _ItemStatus.error)
                      const Positioned(
                        right: 3,
                        top: 3,
                        child: Icon(
                          Icons.error_rounded,
                          size: 16,
                          color: Color(0xFFFF5A5A),
                        ),
                      )
                    else if (item.hasResult && !_isStale(item))
                      const Positioned(
                        right: 3,
                        top: 3,
                        child: Icon(
                          Icons.check_circle_rounded,
                          size: 16,
                          color: Color(0xFF22C55E),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ------------------------------------------------------- compact controls

  /// Algorithm picker: horizontally scrolling effect-preview cards.
  /// Each preview is the synthetic sample actually run through that
  /// algorithm (see AlgorithmPreviews), so the visual character of
  /// every format is visible before choosing.
  Widget _algorithmCards(BuildContext context) {
    final showAuto = _mode == ProcessMode.decrypt;
    final count = ObfuscationAlgorithm.values.length + (showAuto ? 1 : 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 134,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            itemCount: count,
            separatorBuilder: (context, index) =>
                const SizedBox(width: AppTokens.spaceMd),
            itemBuilder: (context, index) {
              if (showAuto && index == 0) return _autoCard(context);
              final algorithm =
                  ObfuscationAlgorithm.values[index - (showAuto ? 1 : 0)];
              return _algorithmCard(context, algorithm);
            },
          ),
        ),
        const SizedBox(height: AppTokens.spaceSm),
        Row(
          children: [
            Expanded(
              child: AnimatedSwitcher(
                duration: AppTokens.motionNormal,
                child: Align(
                  key: ValueKey(_autoActive ? 'auto' : _algorithm.name),
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _autoActive
                        ? '抗转发图直接识别，其余试遍常用参数按自然度排序'
                        : _algorithm.description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppTokens.spaceSm),
            Pressable(
              child: GlassSurface(
                capsule: true,
                onTap: _busy ? null : _showPresetSheet,
                semanticLabel: '参数预设',
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.bookmarks_rounded,
                      size: 15,
                      color: AppColors.label(context),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '预设',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.label(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// The auto-recognition card, first in decrypt mode.
  Widget _autoCard(BuildContext context) {
    final selected = _autoRecognize;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Pressable(
      enabled: !_busy,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _busy || selected
            ? null
            : () {
                HapticFeedback.selectionClick();
                setState(() {
                  _autoRecognize = true;
                  _keyError = null;
                });
              },
        child: AnimatedScale(
          scale: selected && !reduceMotion ? 1.03 : 1,
          duration: AppTokens.motionNormal,
          curve: AppTokens.motionCurve,
          child: AnimatedContainer(
            duration: AppTokens.motionNormal,
            curve: AppTokens.motionCurve,
            width: 106,
            decoration: BoxDecoration(
              gradient: AppTokens.accentGradient,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: selected
                    ? AppTokens.accent
                    : AppColors.hairline(context),
                width: selected ? 2 : 1,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: AppTokens.accent.withValues(alpha: 0.38),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ]
                  : AppColors.softShadow(context),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 74,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const Center(
                        child: Icon(
                          Icons.auto_fix_high_rounded,
                          size: 34,
                          color: Colors.white,
                        ),
                      ),
                      if (selected)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: const BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.check_rounded,
                              size: 14,
                              color: AppTokens.accent,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Text(
                          '自动识别',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '不用知道参数',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.white.withValues(alpha: 0.85),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Recognition candidates for the current item: tap to switch the
  /// applied result.
  Widget _candidateStrip(BuildContext context) {
    final item = _current!;
    final candidates = item.candidates!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              item.candidatesReliable
                  ? Icons.auto_fix_high_rounded
                  : Icons.help_outline_rounded,
              size: 16,
              color: AppColors.secondaryLabel(context),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                item.candidatesReliable
                    ? '识别结果（点按可切换候选）'
                    : '没找到明显匹配，参数可能不在候选集或图片已被压缩',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppTokens.spaceSm),
        SizedBox(
          height: 118,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            itemCount: candidates.length,
            separatorBuilder: (context, index) =>
                const SizedBox(width: AppTokens.spaceSm),
            itemBuilder: (context, index) =>
                _candidateCard(context, item, index),
          ),
        ),
      ],
    );
  }

  Widget _candidateCard(BuildContext context, _Item item, int index) {
    final candidate = item.candidates![index];
    final selected = index == item.candidateIndex && item.hasResult;
    return Pressable(
      enabled: !_busy,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _busy || selected
            ? null
            : () async {
                HapticFeedback.selectionClick();
                setState(() => _busy = true);
                await _applyCandidate(item, index);
                if (mounted) setState(() => _busy = false);
              },
        child: AnimatedContainer(
          duration: AppTokens.motionNormal,
          curve: AppTokens.motionCurve,
          width: 96,
          decoration: BoxDecoration(
            color: AppColors.surface(context),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? AppTokens.accent : AppColors.hairline(context),
              width: selected ? 2 : 1,
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: AppTokens.accent.withValues(alpha: 0.35),
                      blurRadius: 16,
                      offset: const Offset(0, 5),
                    ),
                  ]
                : AppColors.softShadow(context),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(17),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 58,
                  child: candidate.previewPng == null
                      ? ColoredBox(color: AppColors.surfaceMuted(context))
                      : Image.memory(
                          candidate.previewPng!,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                        ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 5, 8, 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          candidate.algorithm.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.label(context),
                          ),
                        ),
                        Text(
                          '${candidate.paramLabel} · 置信 ${candidate.confidence}%',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: AppColors.secondaryLabel(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _algorithmTag(ObfuscationAlgorithm algorithm) => switch (algorithm) {
    ObfuscationAlgorithm.robust => '抗转发 · 免口令还原',
    ObfuscationAlgorithm.tomato => '无密钥 · 可叠加',
    ObfuscationAlgorithm.picEncryptRowColumn => '0–1 密钥',
    ObfuscationAlgorithm.picEncryptRow => '0–1 密钥',
    ObfuscationAlgorithm.rowPixel => '字符串密钥',
    ObfuscationAlgorithm.perPixel => '字符串密钥',
    ObfuscationAlgorithm.block => '字符串 · 补齐尺寸',
  };

  Widget _algorithmCard(BuildContext context, ObfuscationAlgorithm algorithm) {
    final selected = algorithm == _algorithm && !_autoActive;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Pressable(
      enabled: !_busy,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _busy || selected
            ? null
            : () {
                HapticFeedback.selectionClick();
                setState(() {
                  _algorithm = algorithm;
                  _autoRecognize = false;
                  _keyError = null;
                });
                _persistLastUsed();
              },
        child: AnimatedScale(
          scale: selected && !reduceMotion ? 1.03 : 1,
          duration: AppTokens.motionNormal,
          curve: AppTokens.motionCurve,
          child: AnimatedContainer(
            duration: AppTokens.motionNormal,
            curve: AppTokens.motionCurve,
            width: 106,
            decoration: BoxDecoration(
              color: AppColors.surface(context),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: selected
                    ? AppTokens.accent
                    : AppColors.hairline(context),
                width: selected ? 2 : 1,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: AppTokens.accent.withValues(alpha: 0.38),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ]
                  : AppColors.softShadow(context),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(19),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 74,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        AlgorithmPreviewImage(algorithm: algorithm),
                        if (selected)
                          Positioned(
                            top: 6,
                            right: 6,
                            child: Container(
                              width: 22,
                              height: 22,
                              decoration: const BoxDecoration(
                                gradient: AppTokens.accentGradient,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.check_rounded,
                                size: 14,
                                color: Colors.white,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            algorithm.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.label(context),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _algorithmTag(algorithm),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: AppColors.secondaryLabel(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Entry points to the independent playground tools (LSB stego
  /// cover, phantom tank), kept off the main stage.
  Widget _playgroundRow(BuildContext context) {
    Widget entry(IconData icon, String label, Widget page) {
      return Expanded(
        child: Pressable(
          child: GlassSurface(
            capsule: true,
            semanticLabel: label,
            onTap: _busy
                ? null
                : () =>
                      Navigator.of(context)
                          .push(MaterialPageRoute<void>(builder: (_) => page)),
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 18, color: AppColors.label(context)),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.label(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        entry(Icons.face_retouching_natural_rounded, '智能打码', const RedactPage()),
        const SizedBox(width: AppTokens.spaceMd),
        entry(Icons.visibility_off_rounded, '隐写封面', const StegoPage()),
        const SizedBox(width: AppTokens.spaceMd),
        entry(Icons.contrast_rounded, '幻影坦克', const PhantomPage()),
      ],
    );
  }

  /// Compact glass row for the key / times editor, linked to the
  /// selected algorithm card above.
  Widget _keyRow(BuildContext context) {
    return GlassSurface(
      radius: AppTokens.radiusCard,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: _autoActive
          ? Row(
              children: [
                Icon(
                  Icons.auto_fix_high_rounded,
                  size: 19,
                  color: AppColors.secondaryLabel(context),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '无需填密钥：自动试遍常用参数，识别后可切换候选',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.label(context),
                    ),
                  ),
                ),
              ],
            )
          : _keyEditor(context),
    );
  }

  Widget _keyEditor(BuildContext context) {
    switch (_algorithm.keyKind) {
      case KeyKind.none:
        return Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '次数',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.secondaryLabel(context),
                    ),
                  ),
                  Text(
                    '解密填相同次数',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: AppColors.secondaryLabel(context),
                    ),
                  ),
                ],
              ),
            ),
            _stepperButton(
              context,
              icon: Icons.remove_rounded,
              enabled: !_busy && _tomatoTimes > 1,
              onTap: () {
                setState(() => _tomatoTimes--);
                _persistLastUsed();
              },
            ),
            SizedBox(
              width: 34,
              child: Text(
                '$_tomatoTimes',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  color: AppColors.label(context),
                ),
              ),
            ),
            _stepperButton(
              context,
              icon: Icons.add_rounded,
              enabled: !_busy && _tomatoTimes < 99,
              onTap: () {
                setState(() => _tomatoTimes++);
                _persistLastUsed();
              },
            ),
          ],
        );
      case KeyKind.logisticDecimal:
        return _keyField(
          context,
          controller: _logisticKeyController,
          hint: '0–1 小数',
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
        );
      case KeyKind.string:
        return _keyField(
          context,
          controller: _stringKeyController,
          hint: '任意字符串',
          keyboardType: TextInputType.text,
        );
    }
  }

  Widget _stepperButton(
    BuildContext context, {
    required IconData icon,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return Pressable(
      enabled: enabled,
      child: GlassSurface(
        capsule: true,
        onTap: enabled
            ? () {
                HapticFeedback.selectionClick();
                onTap();
              }
            : null,
        child: SizedBox(
          width: 36,
          height: 36,
          child: Icon(
            icon,
            size: 19,
            color: enabled
                ? AppColors.label(context)
                : AppColors.secondaryLabel(context).withValues(alpha: 0.45),
          ),
        ),
      ),
    );
  }

  Widget _keyField(
    BuildContext context, {
    required TextEditingController controller,
    required String hint,
    required TextInputType keyboardType,
  }) {
    return Row(
      children: [
        Icon(
          Icons.key_rounded,
          size: 19,
          color: AppColors.secondaryLabel(context),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '密钥',
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppColors.secondaryLabel(context),
                ),
              ),
              TextField(
                controller: controller,
                enabled: !_busy,
                keyboardType: keyboardType,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.label(context),
                ),
                decoration: InputDecoration(
                  hintText: hint,
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                ),
                onChanged: (_) {
                  setState(() => _keyError = null);
                  _persistLastUsed();
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------ item footer

  Widget _itemFooter(BuildContext context, _Item item) {
    final theme = Theme.of(context);
    final stale = _isStale(item);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(_itemMeta(item), style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            if (_items.length > 1)
              Text(
                '${_selected + 1} / ${_items.length}',
                style: theme.textTheme.bodySmall,
              ),
            const SizedBox(width: AppTokens.spaceSm),
            GestureDetector(
              onTap: _busy
                  ? null
                  : () => setState(() {
                      _items.remove(item);
                      _selected = _selected.clamp(
                        0,
                        math.max(0, _items.length - 1),
                      );
                      _showOriginal = false;
                    }),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(
                  Icons.close_rounded,
                  size: 19,
                  color: AppColors.secondaryLabel(context),
                ),
              ),
            ),
          ],
        ),
        if (item.status == _ItemStatus.error)
          _itemNote(
            context,
            '处理失败：${item.errorMessage}',
            theme.colorScheme.error,
          ),
        if (stale)
          _itemNote(context, '设置已变更，结果已过期，请重新处理', theme.colorScheme.error),
        if (item.hasResult && !stale) ...[
          const SizedBox(height: AppTokens.spaceMd),
          Wrap(
            spacing: AppTokens.spaceSm,
            runSpacing: AppTokens.spaceSm,
            children: [
              _actionChip(
                context,
                icon: Icons.compare_rounded,
                label: '对比查看',
                onTap: () => _viewCompare(item),
              ),
              _actionChip(
                context,
                icon: Icons.save_alt_rounded,
                label: '存相册',
                onTap: () => _saveToAlbum(item),
              ),
              _actionChip(
                context,
                icon: Icons.share_rounded,
                label: '分享',
                onTap: () => _shareItems([item]),
              ),
              _actionChip(
                context,
                icon: Icons.drive_file_move_rounded,
                label: '另存文件',
                onTap: () => _saveAsFile(item),
              ),
              _actionChip(
                context,
                icon: Icons.qr_code_2_rounded,
                label: '网页解码',
                onTap: () => _showWebDecoderSheet(item),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _itemNote(BuildContext context, String text, Color color) {
    return Padding(
      padding: const EdgeInsets.only(top: AppTokens.spaceSm),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
      ),
    );
  }

  Widget _actionChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Pressable(
      child: GlassSurface(
        capsule: true,
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: AppColors.label(context)),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: AppColors.label(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _itemMeta(_Item item) {
    final parts = <String>[];
    if (item.sourceWidth != null) {
      parts.add('${item.sourceWidth}×${item.sourceHeight}');
    }
    parts.add('${(item.sourceBytes.length / 1024).toStringAsFixed(0)} KB');
    if (item.hasResult && item.resultWidth != null) {
      parts.add(
        '→ ${item.resultWidth}×${item.resultHeight} PNG '
        '${(item.resultBytes!.length / 1024).toStringAsFixed(0)} KB',
      );
    }
    return parts.join(' · ');
  }

  // --------------------------------------------------------------- presets

  void _applyPreset(ParamPreset preset) {
    setState(() {
      _mode = preset.mode;
      _algorithm = preset.algorithm;
      _autoRecognize = false;
      _tomatoTimes = preset.tomatoTimes.clamp(1, 99);
      _logisticKeyController.text = '${preset.logisticKey}';
      _stringKeyController.text = preset.stringKey;
      _keyError = null;
      _showOriginal = false;
    });
    _persistLastUsed();
  }

  /// Current UI parameters as a preset, or null when the key field
  /// is invalid (the error is shown inline).
  ParamPreset? _currentAsPreset(String name) {
    final options = _readOptions();
    if (options == null) return null;
    return ParamPreset(
      id: 'current',
      name: name,
      mode: _mode,
      algorithm: _algorithm,
      tomatoTimes: options.tomatoTimes,
      logisticKey: options.logisticKey,
      stringKey: options.stringKey,
    );
  }

  Future<void> _showPresetSheet() async {
    HapticFeedback.lightImpact();
    await showGlassSheet<void>(
      context: context,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final presets = [...builtinPresets, ..._userPresets];
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('参数预设', style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: AppTokens.spaceSm),
                Text(
                  '点按套用。预设只存在本机；参数口令包含密钥明文，只发给信任的人。',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: AppColors.secondaryLabel(context)),
                ),
                const SizedBox(height: AppTokens.spaceMd),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final preset in presets)
                        _presetRow(
                          context,
                          preset,
                          onApply: () {
                            Navigator.of(context).pop();
                            _applyPreset(preset);
                            _showMessage('已套用预设「${preset.name}」');
                          },
                          onDelete: preset.builtin
                              ? null
                              : () async {
                                  await SettingsStore.instance.deletePreset(
                                    preset.id,
                                  );
                                  final updated = await SettingsStore.instance
                                      .presets();
                                  if (!mounted) return;
                                  setState(() => _userPresets = updated);
                                  setSheetState(() {});
                                },
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: AppTokens.spaceMd),
                Wrap(
                  spacing: AppTokens.spaceSm,
                  runSpacing: AppTokens.spaceSm,
                  children: [
                    _actionChip(
                      context,
                      icon: Icons.bookmark_add_rounded,
                      label: '保存当前为预设',
                      onTap: () async {
                        final saved = await _saveCurrentPreset(context);
                        if (saved) setSheetState(() {});
                      },
                    ),
                    _actionChip(
                      context,
                      icon: Icons.copy_rounded,
                      label: '复制参数口令',
                      onTap: () async {
                        final current = _currentAsPreset('口令参数');
                        if (current == null) return;
                        final token = encodeParamToken(
                          mode: current.mode,
                          algorithm: current.algorithm,
                          tomatoTimes: current.tomatoTimes,
                          logisticKey: current.logisticKey,
                          stringKey: current.stringKey,
                        );
                        await Clipboard.setData(
                          ClipboardData(
                            text: '混淆图参数口令（含密钥，粘贴到「混淆图」预设里应用）：$token',
                          ),
                        );
                        _showMessage('参数口令已复制（含密钥明文）');
                      },
                    ),
                    _actionChip(
                      context,
                      icon: Icons.content_paste_rounded,
                      label: '粘贴口令应用',
                      onTap: () async {
                        final data = await Clipboard.getData(
                          Clipboard.kTextPlain,
                        );
                        final preset = data?.text == null
                            ? null
                            : decodeParamToken(data!.text!);
                        if (preset == null) {
                          _showMessage('剪贴板里没有有效的参数口令');
                          return;
                        }
                        if (!context.mounted) return;
                        Navigator.of(context).pop();
                        _applyPreset(preset);
                        _showMessage('已应用口令参数：${preset.subtitle}');
                      },
                    ),
                  ],
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _presetRow(
    BuildContext context,
    ParamPreset preset, {
    required VoidCallback onApply,
    required VoidCallback? onDelete,
  }) {
    return Pressable(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onApply,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  gradient: AppTokens.accentGradient,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  preset.builtin
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_outline_rounded,
                  size: 22,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: AppTokens.spaceMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      preset.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.label(context),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      preset.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              if (onDelete != null)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onDelete,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: AppColors.secondaryLabel(context),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<bool> _saveCurrentPreset(BuildContext sheetContext) async {
    final current = _currentAsPreset('');
    if (current == null) return false;
    final controller = TextEditingController(
      text: '${current.algorithm.displayName} ${current.paramLabel}',
    );
    final name = await showDialog<String>(
      context: sheetContext,
      builder: (dialogContext) => AlertDialog(
        title: const Text('保存为预设'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '预设名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return false;
    await SettingsStore.instance.addPreset(name: name, params: current);
    final updated = await SettingsStore.instance.presets();
    if (!mounted) return false;
    setState(() => _userPresets = updated);
    _showMessage('预设「$name」已保存');
    return true;
  }

  // --------------------------------------------------------------- history

  void _openHistory() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => HistoryPage(onLoad: _loadFromHistory),
      ),
    );
  }

  /// Puts a history entry's source image back on the stage with its
  /// original mode / algorithm / key, ready to re-process.
  Future<void> _loadFromHistory(HistoryEntry entry) async {
    final bytes = await HistoryStore.instance.readSource(entry);
    if (!mounted) return;
    setState(() {
      _mode = entry.mode;
      _algorithm = entry.algorithm;
      _autoRecognize = false;
      _tomatoTimes = entry.tomatoTimes;
      _logisticKeyController.text = '${entry.logisticKey}';
      _stringKeyController.text = entry.stringKey;
      _keyError = null;
    });
    await _addItems([(name: entry.sourceName, bytes: bytes)]);
    if (!mounted) return;
    setState(() {
      _selected = _items.length - 1;
      _showOriginal = false;
    });
    _persistLastUsed();
    _showMessage('已载入历史图片，参数已恢复');
  }

  // ----------------------------------------------------------------- sheets

  Future<void> _showSourceSheet() async {
    HapticFeedback.lightImpact();
    final source = await showGlassSheet<_Source>(
      context: context,
      builder: (sheetContext) {
        final rows =
            <({_Source source, IconData icon, String title, String subtitle})>[
              (
                source: _Source.album,
                icon: Icons.photo_library_rounded,
                title: '相册',
                subtitle: '可多选，批量处理',
              ),
              (
                source: _Source.files,
                icon: Icons.folder_rounded,
                title: '文件',
                subtitle: '从文件 App 选择图片',
              ),
              (
                source: _Source.screenshot,
                icon: Icons.screenshot_monitor_rounded,
                title: '最新截屏',
                subtitle: '直接处理刚截的屏幕图片',
              ),
              (
                source: _Source.clipboard,
                icon: Icons.content_paste_rounded,
                title: '剪贴板',
                subtitle: '处理刚拷贝的图片',
              ),
            ];
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _items.isEmpty ? '选择图片' : '添加图片',
              style: Theme.of(sheetContext).textTheme.headlineSmall,
            ),
            const SizedBox(height: AppTokens.spaceMd),
            for (final row in rows)
              _sheetRow(
                sheetContext,
                icon: row.icon,
                title: row.title,
                subtitle: row.subtitle,
                onTap: () => Navigator.of(sheetContext).pop(row.source),
              ),
            if (_items.isNotEmpty)
              _sheetRow(
                sheetContext,
                icon: Icons.delete_outline_rounded,
                title: '清空已选',
                subtitle: '移除当前 ${_items.length} 张',
                destructive: true,
                onTap: () => Navigator.of(sheetContext).pop(_Source.clear),
              ),
          ],
        );
      },
    );
    if (!mounted || source == null) return;
    switch (source) {
      case _Source.album:
        await _pickFromAlbum();
      case _Source.files:
        await _pickFromFiles();
      case _Source.screenshot:
        await _loadLatestScreenshot();
      case _Source.clipboard:
        await _loadClipboardImage();
      case _Source.clear:
        setState(() {
          _items.clear();
          _selected = 0;
          _showOriginal = false;
        });
    }
  }

  Widget _sheetRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    bool selected = false,
    bool destructive = false,
  }) {
    final titleColor = destructive
        ? Theme.of(context).colorScheme.error
        : AppColors.label(context);
    return Pressable(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  gradient: destructive ? null : AppTokens.accentGradient,
                  color: destructive
                      ? Theme.of(context).colorScheme.error
                            .withValues(alpha: 0.14)
                      : null,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  icon,
                  size: 22,
                  color: destructive
                      ? Theme.of(context).colorScheme.error
                      : Colors.white,
                ),
              ),
              const SizedBox(width: AppTokens.spaceMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        color: titleColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              if (selected)
                const Icon(
                  Icons.check_circle_rounded,
                  size: 22,
                  color: AppTokens.accent,
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _viewCompare(_Item item) {
    final encrypt = _mode == ProcessMode.encrypt;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              CompareSlider(
                originalBytes: item.sourceBytes,
                resultBytes: item.resultBytes!,
                originalLabel: encrypt ? '原图' : '混淆图',
                resultLabel: encrypt ? '混淆图' : '还原图',
              ),
              Positioned(
                top: MediaQuery.paddingOf(context).top + 10,
                left: 16,
                right: 16,
                child: Row(
                  children: [
                    Flexible(
                      child: GlassSurface(
                        capsule: true,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Text(
                          item.outputName(_mode),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.label(context),
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    Pressable(
                      child: GlassSurface(
                        capsule: true,
                        onTap: () => Navigator.of(context).pop(),
                        child: SizedBox(
                          width: 46,
                          height: 46,
                          child: Icon(
                            Icons.close_rounded,
                            size: 21,
                            color: AppColors.label(context),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Deterministic pixel-mosaic artwork for the empty stage: a tidy
/// gradient grid for decrypt, the same cells shuffled for encrypt.
class _MosaicPainter extends CustomPainter {
  const _MosaicPainter({required this.dark, required this.scrambled});

  final bool dark;
  final bool scrambled;

  static const _palette = [
    Color(0xFF00C2D8),
    Color(0xFF0097B7),
    Color(0xFF3E7CB1),
    Color(0xFF6C5CE7),
    Color(0xFF9B7EDE),
    Color(0xFFFFB37A),
    Color(0xFF2ED3A6),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    const cols = 18;
    const rows = 12;
    final cellW = size.width / cols;
    final cellH = size.height / rows;
    final random = math.Random(42);
    final order = List<int>.generate(cols * rows, (i) => i);
    if (scrambled) order.shuffle(random);
    final paint = Paint();
    for (var i = 0; i < order.length; i++) {
      final source = order[i];
      final sx = source % cols;
      final sy = source ~/ cols;
      final dx = i % cols;
      final dy = i ~/ cols;
      final t = (sx + sy) / (cols + rows);
      final color = _palette[(t * (_palette.length - 1)).round()];
      paint.color = color.withValues(alpha: dark ? 0.34 : 0.30);
      final rect = Rect.fromLTWH(
        dx * cellW + 1.5,
        dy * cellH + 1.5,
        cellW - 3,
        cellH - 3,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(5)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_MosaicPainter oldDelegate) =>
      oldDelegate.dark != dark || oldDelegate.scrambled != scrambled;
}
