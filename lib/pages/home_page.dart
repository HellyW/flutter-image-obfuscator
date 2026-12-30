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

  void _viewImage(String title, Uint8List bytes) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          appBar: AppBar(title: Text(title, overflow: TextOverflow.ellipsis)),
          body: InteractiveViewer(
            minScale: 0.5,
            maxScale: 8,
            child: Center(child: Image.memory(bytes)),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final doneCount = _items.where((i) => i.hasResult && !_isStale(i)).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('混淆图'),
        actions: [
          IconButton(
            icon: const Icon(Icons.info_outline),
            tooltip: '说明',
            onPressed: _showAbout,
          ),
        ],
      ),
      body: ListView(
        padding: AppTokens.pagePadding,
        children: [
          SegmentedButton<ProcessMode>(
            segments: const [
              ButtonSegment(
                value: ProcessMode.encrypt,
                icon: Icon(Icons.blur_on_outlined),
                label: Text('混淆生图'),
              ),
              ButtonSegment(
                value: ProcessMode.decrypt,
                icon: Icon(Icons.image_outlined),
                label: Text('解密还原'),
              ),
            ],
            selected: {_mode},
            onSelectionChanged: _busy
                ? null
                : (selection) => setState(() => _mode = selection.first),
          ),
          const SizedBox(height: AppTokens.spaceLg),
          _sectionLabel(theme, '图片'),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _pickFromAlbum,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('从相册选择'),
                ),
              ),
              const SizedBox(width: AppTokens.spaceMd),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _pickFromFiles,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: const Text('从文件选择'),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.spaceMd),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _loadLatestScreenshot,
                  icon: const Icon(Icons.screenshot_monitor_outlined),
                  label: const Text('处理最新截屏'),
                ),
              ),
              const SizedBox(width: AppTokens.spaceMd),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _loadClipboardImage,
                  icon: const Icon(Icons.content_paste_outlined),
                  label: const Text('处理剪贴板图片'),
                ),
              ),
            ],
          ),
          if (_items.isNotEmpty) ...[
            const SizedBox(height: AppTokens.spaceSm),
            Row(
              children: [
                Text(
                  '已选 ${_items.length} 张',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => _items.clear()),
                  child: const Text('清空'),
                ),
              ],
            ),
          ],
          const SizedBox(height: AppTokens.spaceLg),
          _sectionLabel(theme, '算法'),
          Card(
            child: ListTile(
              title: Text(_algorithm.displayName),
              subtitle: Text(_algorithm.description),
              trailing: const Icon(Icons.expand_more),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppTokens.radiusCard),
              ),
              onTap: _busy ? null : _pickAlgorithm,
            ),
          ),
          const SizedBox(height: AppTokens.spaceLg),
          _sectionLabel(
            theme,
            _algorithm.keyKind == KeyKind.none ? '次数' : '密钥',
          ),
          _keyEditor(theme),
          const SizedBox(height: AppTokens.spaceXl),
          FilledButton.icon(
            onPressed: (_items.isEmpty || _busy) ? null : _processAll,
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    _mode == ProcessMode.encrypt
                        ? Icons.blur_on_outlined
                        : Icons.lock_open_outlined,
                  ),
            label: Text(
              _busy
                  ? '处理中 $_busyDone / $_busyTotal'
                  : _mode == ProcessMode.encrypt
                  ? '生成混淆图${_items.length > 1 ? '（${_items.length} 张）' : ''}'
                  : '还原图片${_items.length > 1 ? '（${_items.length} 张）' : ''}',
            ),
          ),
          if (_busy) ...[
            const SizedBox(height: AppTokens.spaceMd),
            LinearProgressIndicator(
              value: _busyTotal == 0 ? null : _busyDone / _busyTotal,
            ),
          ],
          const SizedBox(height: AppTokens.spaceLg),
          _losslessWarning(theme),
          if (doneCount > 1) ...[
            const SizedBox(height: AppTokens.spaceLg),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _saveAllToAlbum,
                    icon: const Icon(Icons.save_alt_outlined),
                    label: const Text('全部存相册'),
                  ),
                ),
                const SizedBox(width: AppTokens.spaceMd),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _shareItems(
                            _items
                                .where((i) => i.hasResult && !_isStale(i))
                                .toList(),
                          ),
                    icon: const Icon(Icons.share_outlined),
                    label: const Text('全部分享'),
                  ),
                ),
              ],
            ),
          ],
          if (_items.isEmpty) ...[
            const SizedBox(height: AppTokens.spaceXl),
            _emptyState(theme),
          ] else ...[
            const SizedBox(height: AppTokens.spaceLg),
            for (final item in _items) ...[
              _itemCard(theme, item),
              const SizedBox(height: AppTokens.spaceMd),
            ],
          ],
        ],
      ),
    );
  }

  Widget _sectionLabel(ThemeData theme, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppTokens.spaceSm, left: 2),
      child: Text(
        text,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _keyEditor(ThemeData theme) {
    switch (_algorithm.keyKind) {
      case KeyKind.none:
        return Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTokens.spaceLg,
              vertical: AppTokens.spaceSm,
            ),
            child: Row(
              children: [
                const Expanded(child: Text('叠加次数（解密时填相同次数）')),
                IconButton(
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: _busy || _tomatoTimes <= 1
                      ? null
                      : () => setState(() => _tomatoTimes--),
                ),
                SizedBox(
                  width: 40,
                  child: Text(
                    '$_tomatoTimes',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.add_circle_outline),
                  onPressed: _busy || _tomatoTimes >= 99
                      ? null
                      : () => setState(() => _tomatoTimes++),
                ),
              ],
            ),
          ),
        );
      case KeyKind.logisticDecimal:
        return TextField(
          controller: _logisticKeyController,
          enabled: !_busy,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            hintText: '0 和 1 之间的小数',
            helperText: '默认 0.666；解密必须填完全相同的小数',
            errorText: _keyError,
            prefixIcon: const Icon(Icons.key_outlined),
          ),
          onChanged: (_) => setState(() => _keyError = null),
        );
      case KeyKind.string:
        return TextField(
          controller: _stringKeyController,
          enabled: !_busy,
          decoration: InputDecoration(
            hintText: '任意字符串',
            helperText: '默认 0.666；解密必须填完全相同的字符串（含空格）',
            errorText: _keyError,
            prefixIcon: const Icon(Icons.key_outlined),
          ),
          onChanged: (_) => setState(() => _keyError = null),
        );
    }
  }

  Widget _losslessWarning(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(AppTokens.spaceMd),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(AppTokens.radiusCard),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.warning_amber_outlined,
            size: 20,
            color: scheme.onTertiaryContainer,
          ),
          const SizedBox(width: AppTokens.spaceSm),
          Expanded(
            child: Text(
              '输出为 PNG 无损图。发送时必须以原图 / 文件方式无损传递，'
              '任何二次压缩、截图或转码都会破坏像素顺序，导致无法还原。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onTertiaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyState(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.spaceXl),
      child: Column(
        children: [
          Icon(
            Icons.image_search_outlined,
            size: 48,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: AppTokens.spaceMd),
          Text(
            _mode == ProcessMode.encrypt
                ? '选择图片，生成一张看不出内容的混淆图'
                : '选择混淆图，用相同算法与密钥还原',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _itemCard(ThemeData theme, _Item item) {
    final stale = _isStale(item);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.spaceMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _thumbnail(item.name, item.sourceBytes),
                if (item.hasResult) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppTokens.spaceSm,
                      vertical: 28,
                    ),
                    child: Icon(
                      Icons.arrow_forward,
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  _thumbnail(item.outputName(_mode), item.resultBytes!),
                ],
                const SizedBox(width: AppTokens.spaceMd),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _itemMeta(item),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (item.status == _ItemStatus.processing)
                        const Padding(
                          padding: EdgeInsets.only(top: 6),
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      if (item.status == _ItemStatus.error)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            '处理失败：${item.errorMessage}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                          ),
                        ),
                      if (stale)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            '设置已变更，结果已过期，请重新处理',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: '移除',
                  onPressed: _busy
                      ? null
                      : () => setState(() => _items.remove(item)),
                ),
              ],
            ),
            if (item.hasResult && !stale) ...[
              const SizedBox(height: AppTokens.spaceMd),
              Wrap(
                spacing: AppTokens.spaceSm,
                runSpacing: AppTokens.spaceSm,
                children: [
                  OutlinedButton.icon(
                    onPressed: () =>
                        _viewImage(item.outputName(_mode), item.resultBytes!),
                    icon: const Icon(Icons.zoom_in_outlined, size: 18),
                    label: const Text('查看'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _saveToAlbum(item),
                    icon: const Icon(Icons.save_alt_outlined, size: 18),
                    label: const Text('存相册'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _shareItems([item]),
                    icon: const Icon(Icons.share_outlined, size: 18),
                    label: const Text('分享'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _saveAsFile(item),
                    icon: const Icon(Icons.drive_file_move_outlined, size: 18),
                    label: const Text('另存文件'),
                  ),
                ],
              ),
            ],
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

  Widget _thumbnail(String title, Uint8List bytes) {
    return GestureDetector(
      onTap: () => _viewImage(title, bytes),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppTokens.radiusControl),
        child: Image.memory(
          bytes,
          width: 72,
          height: 72,
          fit: BoxFit.cover,
          cacheWidth: 216,
          errorBuilder: (context, error, stackTrace) => Container(
            width: 72,
            height: 72,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: const Icon(Icons.broken_image_outlined),
          ),
        ),
      ),
    );
  }

  Future<void> _pickAlgorithm() async {
    final theme = Theme.of(context);
    final selected = await showModalBottomSheet<ObfuscationAlgorithm>(
      context: context,
      builder: (context) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: AppTokens.spaceLg),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.spaceLg,
                  AppTokens.spaceSm,
                  AppTokens.spaceLg,
                  AppTokens.spaceSm,
                ),
                child: Text(
                  '选择算法（解密必须与混淆时一致）',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (final algorithm in ObfuscationAlgorithm.values)
                ListTile(
                  title: Text(algorithm.displayName),
                  subtitle: Text(algorithm.description),
                  trailing: algorithm == _algorithm
                      ? Icon(
                          Icons.check_circle,
                          color: theme.colorScheme.primary,
                        )
                      : const Icon(Icons.circle_outlined),
                  onTap: () => Navigator.of(context).pop(algorithm),
                ),
            ],
          ),
        );
      },
    );
    if (selected != null && mounted) {
      setState(() {
        _algorithm = selected;
        _keyError = null;
      });
    }
  }

  void _showAbout() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('关于混淆图'),
        content: const SingleChildScrollView(
          child: Text(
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
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }
}
