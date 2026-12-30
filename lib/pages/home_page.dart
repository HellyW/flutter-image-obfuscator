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
import '../widgets/glass.dart';

enum _ItemStatus { idle, processing, done, error }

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
  bool _busy = false;
  int _busyDone = 0;
  int _busyTotal = 0;

  @override
  void initState() {
    super.initState();
    PlatformBridge.onEntry(_applyEntry);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final entry = await PlatformBridge.initialEntry();
      if (entry != null && mounted) _applyEntry(entry);
    });
  }

  /// Applies an external entry: share-sheet images, an app shortcut or
  /// the imageobfuscator:// URL scheme. The image is preloaded and the
  /// user stays on the mode/algorithm selection to process in one tap.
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
    final newItems = [
      for (final p in picked) _Item(name: p.name, sourceBytes: p.bytes),
    ];
    setState(() => _items.addAll(newItems));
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
        // Dimensions are cosmetic here; decoding errors surface on process.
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

  Future<void> _processAll() async {
    if (_items.isEmpty || _busy) return;
    final options = _readOptions();
    if (options == null) return;
    final signature = _signature;
    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _busyDone = 0;
      _busyTotal = _items.length;
    });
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
      } catch (e) {
        failures++;
        if (!mounted) return;
        setState(() {
          item.status = _ItemStatus.error;
          item.errorMessage = e is FormatException ? e.message : '$e';
        });
      }
      if (!mounted) return;
      setState(() => _busyDone++);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (failures > 0) {
      _showMessage('$failures 张处理失败，详情见列表');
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
                  topInset + 84,
                  AppTokens.pageInset,
                  168,
                ),
                children: [
                  Entrance(index: 0, child: _header(context)),
                  const SizedBox(height: AppTokens.spaceXl),
                  Entrance(index: 1, child: _imageSection(context)),
                  const SizedBox(height: AppTokens.spaceLg),
                  Entrance(index: 2, child: _sourceRow(context)),
                  const SizedBox(height: AppTokens.spaceXxl),
                  Entrance(index: 3, child: _algorithmSection(context)),
                  const SizedBox(height: AppTokens.spaceXl),
                  Entrance(index: 4, child: _keySection(context)),
                  const SizedBox(height: AppTokens.spaceLg),
                  Entrance(index: 5, child: _losslessNote(context)),
                  if (doneCount > 1) ...[
                    const SizedBox(height: AppTokens.spaceLg),
                    _batchActions(context),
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
                setState(() => _mode = mode);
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
                  if (_busy) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 2, 10, 10),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: _busyTotal == 0
                              ? null
                              : _busyDone / _busyTotal,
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
    final label = _busy
        ? '处理中 $_busyDone / $_busyTotal'
        : _items.isEmpty
        ? '先选择图片'
        : _mode == ProcessMode.encrypt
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
                    _mode == ProcessMode.encrypt
                        ? Icons.blur_on_rounded
                        : Icons.lock_open_rounded,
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

  // ---------------------------------------------------------------- header

  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    final encrypt = _mode == ProcessMode.encrypt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: Color(0xFF22C55E),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 7),
            Text(
              '完全离线 · 本地处理',
              style: theme.textTheme.labelLarge?.copyWith(
                color: AppTokens.accent,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppTokens.spaceSm),
        AnimatedSwitcher(
          duration: AppTokens.motionNormal,
          switchInCurve: AppTokens.motionCurve,
          switchOutCurve: AppTokens.motionCurve,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.12),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          ),
          child: Text(
            encrypt ? '生成混淆图' : '还原混淆图',
            key: ValueKey(_mode),
            style: theme.textTheme.displaySmall,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          encrypt
              ? '把像素按规则打乱，生成一张看不出内容的图片；相同算法与密钥即可逐像素还原。'
              : '用与混淆时相同的算法与密钥，把混淆图逐像素还原。',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: AppColors.secondaryLabel(context),
          ),
        ),
      ],
    );
  }

  Widget _sectionHeader(
    BuildContext context,
    String title, {
    Widget? trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppTokens.spaceMd),
      child: Row(
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: AppColors.secondaryLabel(context),
              letterSpacing: 1.2,
            ),
          ),
          const Spacer(),
          ?trailing,
        ],
      ),
    );
  }

  // ----------------------------------------------------------------- image

  Widget _imageSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader(
          context,
          '图片',
          trailing: _items.isEmpty
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '已选 ${_items.length} 张',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(width: AppTokens.spaceSm),
                    GestureDetector(
                      onTap: _busy
                          ? null
                          : () => setState(() => _items.clear()),
                      child: Text(
                        '清空',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppTokens.accent,
                        ),
                      ),
                    ),
                  ],
                ),
        ),
        if (_items.isEmpty)
          _emptyStage(context)
        else
          for (var i = 0; i < _items.length; i++) ...[
            Entrance(index: i, child: _itemCard(context, _items[i])),
            if (i != _items.length - 1)
              const SizedBox(height: AppTokens.spaceLg),
          ],
      ],
    );
  }

  Widget _emptyStage(BuildContext context) {
    final theme = Theme.of(context);
    final encrypt = _mode == ProcessMode.encrypt;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface(context),
        borderRadius: BorderRadius.circular(AppTokens.radiusStage),
        border: Border.all(color: AppColors.hairline(context)),
        boxShadow: AppColors.softShadow(context),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppTokens.radiusStage),
        child: Column(
          children: [
            SizedBox(
              height: 168,
              width: double.infinity,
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
                    child: GlassSurface(
                      capsule: true,
                      child: SizedBox(
                        width: 64,
                        height: 64,
                        child: Icon(
                          encrypt ? Icons.blur_on_rounded : Icons.image_rounded,
                          size: 30,
                          color: AppColors.label(context),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
              child: Column(
                children: [
                  Text(
                    encrypt ? '选择图片，开始混淆' : '选择混淆图，开始还原',
                    style: theme.textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    encrypt
                        ? '支持批量多选；截屏后也可以直接处理最新截屏。'
                        : '与网页版 / 其他 App 的同格式混淆图互通，密钥需完全一致。',
                    style: theme.textTheme.bodySmall,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sourceRow(BuildContext context) {
    final sources = <({IconData icon, String label, VoidCallback action})>[
      (icon: Icons.photo_library_rounded, label: '相册', action: _pickFromAlbum),
      (icon: Icons.folder_rounded, label: '文件', action: _pickFromFiles),
      (
        icon: Icons.screenshot_monitor_rounded,
        label: '最新截屏',
        action: _loadLatestScreenshot,
      ),
      (
        icon: Icons.content_paste_rounded,
        label: '剪贴板',
        action: _loadClipboardImage,
      ),
    ];
    return Row(
      children: [
        for (var i = 0; i < sources.length; i++) ...[
          Expanded(child: _sourceButton(context, sources[i])),
          if (i != sources.length - 1) const SizedBox(width: AppTokens.spaceMd),
        ],
      ],
    );
  }

  Widget _sourceButton(
    BuildContext context,
    ({IconData icon, String label, VoidCallback action}) source,
  ) {
    return Pressable(
      enabled: !_busy,
      child: GlassSurface(
        radius: AppTokens.radiusCard,
        onTap: _busy
            ? null
            : () {
                HapticFeedback.lightImpact();
                source.action();
              },
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                gradient: AppTokens.accentGradient,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(source.icon, size: 21, color: Colors.white),
            ),
            const SizedBox(height: 9),
            Text(
              source.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.label(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _itemCard(BuildContext context, _Item item) {
    final theme = Theme.of(context);
    final stale = _isStale(item);
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface(context),
        borderRadius: BorderRadius.circular(AppTokens.radiusCard),
        border: Border.all(color: AppColors.hairline(context)),
        boxShadow: AppColors.softShadow(context),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _itemImageArea(context, item),
          const SizedBox(height: AppTokens.spaceMd),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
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
                    const SizedBox(height: 3),
                    Text(_itemMeta(item), style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              GestureDetector(
                onTap: _busy ? null : () => setState(() => _items.remove(item)),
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
                  onTap: () =>
                      _viewImage(item.outputName(_mode), item.resultBytes!),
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
      ),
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

  Widget _itemImageArea(BuildContext context, _Item item) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppTokens.radiusControl),
      child: AspectRatio(
        aspectRatio: 16 / 10,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _previewImage(
                    item.name,
                    item.sourceBytes,
                    label: item.hasResult ? '原图' : null,
                  ),
                ),
                if (item.hasResult) ...[
                  const SizedBox(width: 2),
                  Expanded(
                    child: _previewImage(
                      item.outputName(_mode),
                      item.resultBytes!,
                      label: _mode == ProcessMode.encrypt ? '混淆图' : '还原图',
                    ),
                  ),
                ],
              ],
            ),
            if (item.hasResult)
              Center(
                child: GlassSurface(
                  capsule: true,
                  child: SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(
                      Icons.arrow_forward_rounded,
                      size: 18,
                      color: AppColors.label(context),
                    ),
                  ),
                ),
              ),
            if (item.status == _ItemStatus.processing)
              ColoredBox(
                color: Colors.black.withValues(alpha: 0.35),
                child: const Center(
                  child: CircularProgressIndicator(color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _previewImage(String title, Uint8List bytes, {String? label}) {
    return GestureDetector(
      onTap: () => _viewImage(title, bytes),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(
            bytes,
            fit: BoxFit.cover,
            cacheWidth: 720,
            errorBuilder: (context, error, stackTrace) => ColoredBox(
              color: AppColors.surfaceMuted(context),
              child: Icon(
                Icons.broken_image_rounded,
                color: AppColors.secondaryLabel(context),
              ),
            ),
          ),
          if (label != null)
            Positioned(
              left: 10,
              bottom: 10,
              child: GlassSurface(
                capsule: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.label(context),
                  ),
                ),
              ),
            ),
        ],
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

  // ------------------------------------------------------------- algorithm

  Widget _algorithmSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader(context, '算法'),
        SizedBox(
          height: 46,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            itemCount: ObfuscationAlgorithm.values.length,
            separatorBuilder: (context, index) =>
                const SizedBox(width: AppTokens.spaceSm),
            itemBuilder: (context, index) =>
                _algorithmChip(context, ObfuscationAlgorithm.values[index]),
          ),
        ),
        const SizedBox(height: AppTokens.spaceMd),
        AnimatedSwitcher(
          duration: AppTokens.motionNormal,
          child: Align(
            key: ValueKey(_algorithm),
            alignment: Alignment.centerLeft,
            child: Text(
              _algorithm.description,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
      ],
    );
  }

  Widget _algorithmChip(BuildContext context, ObfuscationAlgorithm algorithm) {
    final selected = algorithm == _algorithm;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (selected) ...[
          const Icon(Icons.check_rounded, size: 16, color: Colors.white),
          const SizedBox(width: 5),
        ],
        Text(
          algorithm.displayName,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : AppColors.label(context),
          ),
        ),
      ],
    );
    return Pressable(
      enabled: !_busy,
      child: selected
          ? GestureDetector(
              onTap: null,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: AppTokens.accentGradient,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [
                    BoxShadow(
                      color: AppTokens.accent.withValues(alpha: 0.35),
                      blurRadius: 14,
                      offset: const Offset(0, 5),
                    ),
                  ],
                ),
                child: content,
              ),
            )
          : GlassSurface(
              capsule: true,
              onTap: _busy
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _algorithm = algorithm;
                        _keyError = null;
                      });
                    },
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Center(child: content),
            ),
    );
  }

  // ------------------------------------------------------------------- key

  Widget _keySection(BuildContext context) {
    final isTimes = _algorithm.keyKind == KeyKind.none;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader(context, isTimes ? '次数' : '密钥'),
        GlassSurface(
          radius: AppTokens.radiusCard,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: _keyEditor(context),
        ),
      ],
    );
  }

  Widget _keyEditor(BuildContext context) {
    final theme = Theme.of(context);
    switch (_algorithm.keyKind) {
      case KeyKind.none:
        return Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('叠加次数', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 3),
                  Text('解密时填相同次数', style: theme.textTheme.bodySmall),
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
              width: 44,
              child: Text(
                '$_tomatoTimes',
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall,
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
          hint: '0 和 1 之间的小数',
          helper: '默认 0.666；解密必须填完全相同的小数',
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
        );
      case KeyKind.string:
        return _keyField(
          context,
          controller: _stringKeyController,
          hint: '任意字符串',
          helper: '默认 0.666；解密必须填完全相同的字符串（含空格）',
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
          width: 40,
          height: 40,
          child: Icon(
            icon,
            size: 20,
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
    required String helper,
    required TextInputType keyboardType,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.key_rounded,
              size: 20,
              color: AppColors.secondaryLabel(context),
            ),
            const SizedBox(width: AppTokens.spaceMd),
            Expanded(
              child: TextField(
                controller: controller,
                enabled: !_busy,
                keyboardType: keyboardType,
                style: theme.textTheme.titleMedium,
                decoration: InputDecoration(hintText: hint),
                onChanged: (_) => setState(() => _keyError = null),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          _keyError ?? helper,
          style: theme.textTheme.bodySmall?.copyWith(
            color: _keyError == null
                ? AppColors.secondaryLabel(context)
                : theme.colorScheme.error,
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ misc

  Widget _losslessNote(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(
        color: AppColors.surfaceMuted(context),
        borderRadius: BorderRadius.circular(AppTokens.radiusControl),
        border: Border.all(color: AppColors.hairline(context)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_rounded, size: 18, color: AppTokens.accent),
          const SizedBox(width: AppTokens.spaceSm),
          Expanded(
            child: Text(
              '输出为 PNG 无损图，发送时请用原图 / 文件方式；'
              '二次压缩、截图或转码都会破坏像素顺序，导致无法还原。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  Widget _batchActions(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _actionChip(
            context,
            icon: Icons.save_alt_rounded,
            label: '全部存相册',
            onTap: _busy ? () {} : _saveAllToAlbum,
          ),
        ),
        const SizedBox(width: AppTokens.spaceMd),
        Expanded(
          child: _actionChip(
            context,
            icon: Icons.share_rounded,
            label: '全部分享',
            onTap: _busy
                ? () {}
                : () => _shareItems(
                    _items.where((i) => i.hasResult && !_isStale(i)).toList(),
                  ),
          ),
        ),
      ],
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
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: GlassSurface(
              radius: 28,
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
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
                  Text('关于混淆图', style: theme.textTheme.headlineSmall),
                  const SizedBox(height: AppTokens.spaceMd),
                  Text(
                    '把图片的像素按规则打乱，生成一张看不出内容的混淆图；'
                    '用相同算法与密钥即可逐像素还原。\n\n'
                    '• 必须无损传递：输出是 PNG，发送时请用原图 / 文件方式；'
                    '二次压缩、截图、转码都会破坏还原。\n'
                    '• 混淆不是加密：它只能挡住随手一瞥，知道算法与密钥的人'
                    '（小番茄甚至无需密钥）都能还原，请勿用于保护敏感内容。\n'
                    '• 方块算法会把尺寸补齐到 32 的倍数，还原后可能带补边，'
                    '原图位于左上角。\n'
                    '• 动图（GIF 等）只处理第一帧。\n\n'
                    '算法格式与开源库 ObfuscationUtils（MIT）兼容，'
                    '同算法同密钥的混淆图可跨工具互还原。',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: AppColors.secondaryLabel(context),
                    ),
                  ),
                  const SizedBox(height: AppTokens.spaceXl),
                  Pressable(
                    child: GestureDetector(
                      onTap: () => Navigator.of(context).pop(),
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
            ),
          ),
        );
      },
    );
  }
}

/// Deterministic pixel-mosaic artwork for the empty stage: a tidy gradient
/// grid for decrypt, the same cells shuffled for encrypt — a quiet visual
/// metaphor for what the app does.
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
    const rows = 7;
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
    // Fade the mosaic into the card at the bottom edge.
    final fade = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.transparent,
          dark ? const Color(0xFF171B24) : Colors.white,
        ],
        stops: const [0.55, 1],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, fade);
  }

  @override
  bool shouldRepaint(_MosaicPainter oldDelegate) =>
      oldDelegate.dark != dark || oldDelegate.scrambled != scrambled;
}
