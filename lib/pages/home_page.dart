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
import '../services/platform_bridge.dart';
import '../services/processor.dart';
import '../theme/app_theme.dart';
import '../widgets/algorithm_preview.dart';
import '../widgets/glass.dart';
import '../widgets/pixel_morph.dart';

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
    _logisticKeyController.dispose();
    _stringKeyController.dispose();
    _animSource?.dispose();
    _animResult?.dispose();
    super.dispose();
  }

  String get _signature =>
      '${_mode.name}|${_algorithm.name}|$_tomatoTimes|'
      '${_logisticKeyController.text.trim()}|${_stringKeyController.text}';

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

  Future<void> _processAll() async {
    if (_items.isEmpty || _busy) return;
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
          item.status = _ItemStatus.done;
        });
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
                  const SizedBox(height: AppTokens.spaceLg),
                  Entrance(index: 2, child: _algorithmCards(context)),
                  const SizedBox(height: AppTokens.spaceMd),
                  Entrance(index: 3, child: _keyRow(context)),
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
                    onTap: _showAbout,
                    child: SizedBox(
                      width: 52,
                      height: 52,
                      child: Icon(
                        Icons.info_outline_rounded,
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
                });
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
        ? '${encrypt ? '混淆中' : '解密中'}'
              '${_busyTotal > 1 ? ' $_busyDone / $_busyTotal' : '…'}'
        : _items.isEmpty
        ? '先点图片选择'
        : encrypt
        ? '生成混淆图${_items.length > 1 ? ' · ${_items.length} 张' : ''}'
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 134,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            itemCount: ObfuscationAlgorithm.values.length,
            separatorBuilder: (context, index) =>
                const SizedBox(width: AppTokens.spaceMd),
            itemBuilder: (context, index) =>
                _algorithmCard(context, ObfuscationAlgorithm.values[index]),
          ),
        ),
        const SizedBox(height: AppTokens.spaceSm),
        AnimatedSwitcher(
          duration: AppTokens.motionNormal,
          child: Align(
            key: ValueKey(_algorithm),
            alignment: Alignment.centerLeft,
            child: Text(
              _algorithm.description,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
      ],
    );
  }

  String _algorithmTag(ObfuscationAlgorithm algorithm) => switch (algorithm) {
    ObfuscationAlgorithm.tomato => '无密钥 · 可叠加',
    ObfuscationAlgorithm.picEncryptRowColumn => '0–1 密钥',
    ObfuscationAlgorithm.picEncryptRow => '0–1 密钥',
    ObfuscationAlgorithm.rowPixel => '字符串密钥',
    ObfuscationAlgorithm.perPixel => '字符串密钥',
    ObfuscationAlgorithm.block => '字符串 · 补齐尺寸',
  };

  Widget _algorithmCard(BuildContext context, ObfuscationAlgorithm algorithm) {
    final selected = algorithm == _algorithm;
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

  /// Compact glass row for the key / times editor, linked to the
  /// selected algorithm card above.
  Widget _keyRow(BuildContext context) {
    return GlassSurface(
      radius: AppTokens.radiusCard,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: _keyEditor(context),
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
              onTap: () => setState(() => _tomatoTimes--),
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
              onTap: () => setState(() => _tomatoTimes++),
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
                onChanged: (_) => setState(() => _keyError = null),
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
                icon: Icons.zoom_in_rounded,
                label: '查看',
                onTap: () => _viewImage(
                  _showOriginal ? item.name : item.outputName(_mode),
                  _showOriginal ? item.sourceBytes : item.resultBytes!,
                ),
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

  // ----------------------------------------------------------------- sheets

  Widget _sheetShell(BuildContext context, Widget child) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: GlassSurface(
          radius: 28,
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 5,
                  decoration: BoxDecoration(
                    color: AppColors.secondaryLabel(context)
                        .withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: AppTokens.spaceLg),
              child,
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showSourceSheet() async {
    HapticFeedback.lightImpact();
    final source = await showModalBottomSheet<_Source>(
      context: context,
      isScrollControlled: true,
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
        return _sheetShell(
          sheetContext,
          Column(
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
          ),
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

  void _viewImage(String title, Uint8List bytes) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              InteractiveViewer(
                minScale: 0.5,
                maxScale: 8,
                child: Center(child: Image.memory(bytes)),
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
                          title,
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

  void _showAbout() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return _sheetShell(
          sheetContext,
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('关于混淆图', style: theme.textTheme.headlineSmall),
              const SizedBox(height: AppTokens.spaceMd),
              Text(
                '点图片即可选图（相册 / 文件 / 最新截屏 / 剪贴板），'
                '像素按规则打乱生成混淆图，同算法同密钥逐像素还原。'
                '全部本地处理，完全离线，不走网络。\n\n'
                '• 必须无损传递：输出是 PNG，发送时请用原图 / 文件方式；'
                '二次压缩、截图、转码都会破坏还原。\n'
                '• 混淆不是加密：它只能挡住随手一瞥，知道算法与密钥的人'
                '（小番茄甚至无需密钥）都能还原，请勿用于保护敏感内容。\n'
                '• 方块算法会把尺寸补齐到 32 的倍数，还原后可能带补边，'
                '原图位于左上角。\n'
                '• 动图（GIF 等）只处理第一帧。\n'
                '• 快捷指令：iOS 可用「混淆图片 / 解密图片」动作，'
                '配合截屏自动化直接处理屏幕图片。\n\n'
                '算法格式与开源库 ObfuscationUtils（MIT）兼容，'
                '同算法同密钥的混淆图可跨工具互还原。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: AppColors.secondaryLabel(sheetContext),
                ),
              ),
              const SizedBox(height: AppTokens.spaceXl),
              Pressable(
                child: GestureDetector(
                  onTap: () => Navigator.of(sheetContext).pop(),
                  child: Container(
                    height: 52,
                    decoration: BoxDecoration(
                      gradient: AppTokens.accentGradient,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: const Center(
                      child: Text(
                        '知道了',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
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
