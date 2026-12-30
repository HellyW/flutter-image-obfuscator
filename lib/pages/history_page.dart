import 'dart:io';

import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../obfuscation/obfuscation.dart';
import '../services/history_store.dart';
import '../theme/app_theme.dart';
import '../widgets/about_sheet.dart';
import '../widgets/glass.dart';

/// Local history: every in-app process, newest first. Stored only on
/// this device (see HistoryStore); clearable at any time.
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.onLoad, this.store});

  /// Loads an entry's source image back onto the home stage with its
  /// original settings. Awaited before popping back home.
  final Future<void> Function(HistoryEntry entry) onLoad;

  /// Injectable for tests; defaults to the app singleton.
  final HistoryStore? store;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  HistoryStore get _store => widget.store ?? HistoryStore.instance;

  List<HistoryEntry>? _entries;
  ProcessMode? _filter;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final entries = await _store.list();
      if (mounted) setState(() => _entries = entries);
    } catch (_) {
      // Storage unavailable: show the empty state, never spin forever.
      if (mounted) setState(() => _entries = const []);
    }
  }

  List<HistoryEntry> get _visible {
    final all = _entries ?? const <HistoryEntry>[];
    final filter = _filter;
    return filter == null ? all : all.where((e) => e.mode == filter).toList();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _confirmClear() async {
    final count = _entries?.length ?? 0;
    if (count == 0) return;
    final confirmed = await showGlassSheet<bool>(
      context: context,
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '清空全部历史？',
            style: Theme.of(sheetContext).textTheme.headlineSmall,
          ),
          const SizedBox(height: AppTokens.spaceMd),
          Text(
            '将删除本机保存的 $count 条历史（含原图与结果图），此操作不可恢复。'
            '已保存到相册或分享出去的图片不受影响。',
            style: Theme.of(sheetContext).textTheme.bodyMedium
                ?.copyWith(color: AppColors.secondaryLabel(sheetContext)),
          ),
          const SizedBox(height: AppTokens.spaceXl),
          _sheetButton(
            sheetContext,
            label: '清空',
            destructive: true,
            onTap: () => Navigator.of(sheetContext).pop(true),
          ),
          const SizedBox(height: AppTokens.spaceSm),
          _sheetButton(
            sheetContext,
            label: '取消',
            onTap: () => Navigator.of(sheetContext).pop(false),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _store.clear();
    await _reload();
    _showMessage('历史已清空');
  }

  Widget _sheetButton(
    BuildContext context, {
    required String label,
    required VoidCallback onTap,
    bool destructive = false,
  }) {
    return Pressable(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 52,
          decoration: BoxDecoration(
            gradient: destructive ? null : AppTokens.accentGradient,
            color: destructive ? Theme.of(context).colorScheme.error : null,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Center(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    final entries = _entries;
    final visible = _visible;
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
              child: entries == null
                  ? const Center(child: CircularProgressIndicator())
                  : entries.isEmpty
                  ? _emptyState(context)
                  : ListView(
                      padding: EdgeInsets.fromLTRB(
                        AppTokens.pageInset,
                        topInset + 82,
                        AppTokens.pageInset,
                        40,
                      ),
                      children: [
                        _filterRow(context),
                        const SizedBox(height: AppTokens.spaceLg),
                        if (visible.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 64),
                            child: Text(
                              '这个分类下还没有记录',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: AppColors.secondaryLabel(context),
                                  ),
                            ),
                          )
                        else
                          GridView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 190,
                                  mainAxisSpacing: 14,
                                  crossAxisSpacing: 14,
                                  childAspectRatio: 0.78,
                                ),
                            itemCount: visible.length,
                            itemBuilder: (context, index) =>
                                _entryCard(context, visible[index]),
                          ),
                        const SizedBox(height: AppTokens.spaceXl),
                        Text(
                          '历史仅保存在本机，最多 100 条 / 200 MB，超限自动清理最旧的。',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
            ),
          ),
          _header(context),
        ],
      ),
    );
  }

  Widget _header(BuildContext context) {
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
                _roundButton(
                  context,
                  icon: Icons.arrow_back_rounded,
                  label: '返回',
                  onTap: () => Navigator.of(context).pop(),
                ),
                const SizedBox(width: AppTokens.spaceMd),
                Expanded(
                  child: GlassSurface(
                    capsule: true,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: SizedBox(
                      height: 52,
                      child: Row(
                        children: [
                          Icon(
                            Icons.history_rounded,
                            size: 20,
                            color: AppColors.label(context),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '历史记录',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: AppColors.label(context),
                            ),
                          ),
                          const Spacer(),
                          if ((_entries?.length ?? 0) > 0)
                            Text(
                              '${_entries!.length} 条',
                              style: TextStyle(
                                fontSize: 13,
                                color: AppColors.secondaryLabel(context),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppTokens.spaceMd),
                _roundButton(
                  context,
                  icon: Icons.info_outline_rounded,
                  label: '关于混淆图',
                  onTap: () => showAboutSheet(context),
                ),
                if ((_entries?.length ?? 0) > 0) ...[
                  const SizedBox(width: AppTokens.spaceSm),
                  _roundButton(
                    context,
                    icon: Icons.delete_outline_rounded,
                    label: '清空全部历史',
                    onTap: _confirmClear,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _roundButton(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Pressable(
      child: GlassSurface(
        capsule: true,
        onTap: onTap,
        semanticLabel: label,
        child: SizedBox(
          width: 52,
          height: 52,
          child: Icon(icon, size: 22, color: AppColors.label(context)),
        ),
      ),
    );
  }

  Widget _filterRow(BuildContext context) {
    Widget chip(String label, ProcessMode? value) {
      final selected = _filter == value;
      return Pressable(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _filter = value);
          },
          child: AnimatedContainer(
            duration: AppTokens.motionFast,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
            decoration: BoxDecoration(
              gradient: selected ? AppTokens.accentGradient : null,
              color: selected ? null : AppColors.surface(context),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: AppColors.hairline(context)),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: selected ? Colors.white : AppColors.label(context),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        chip('全部', null),
        const SizedBox(width: AppTokens.spaceSm),
        chip('混淆', ProcessMode.encrypt),
        const SizedBox(width: AppTokens.spaceSm),
        chip('解密', ProcessMode.decrypt),
      ],
    );
  }

  Widget _emptyState(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    return Padding(
      padding: EdgeInsets.fromLTRB(32, topInset + 120, 32, 40),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          GlassSurface(
            capsule: true,
            child: SizedBox(
              width: 84,
              height: 84,
              child: Icon(
                Icons.history_rounded,
                size: 38,
                color: AppColors.label(context),
              ),
            ),
          ),
          const SizedBox(height: AppTokens.spaceLg),
          Text('还没有历史记录', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: AppTokens.spaceSm),
          Text(
            '在 App 内混淆或还原图片后，结果会自动保存在这里，'
            '方便回看、再分享或重新处理。\n历史仅存在本机，可随时清空。',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: AppColors.secondaryLabel(context)),
          ),
        ],
      ),
    );
  }

  Widget _entryCard(BuildContext context, HistoryEntry entry) {
    final encrypt = entry.mode == ProcessMode.encrypt;
    return Pressable(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openDetail(entry),
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.surface(context),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.hairline(context)),
            boxShadow: AppColors.softShadow(context),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(19),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      FutureBuilder<File>(
                        future: _store.thumbFileOf(entry),
                        builder: (context, snapshot) {
                          final file = snapshot.data;
                          if (file == null) {
                            return ColoredBox(
                              color: AppColors.surfaceMuted(context),
                            );
                          }
                          return Image.file(
                            file,
                            fit: BoxFit.cover,
                            cacheWidth: 420,
                            errorBuilder: (context, error, stackTrace) =>
                                ColoredBox(
                                  color: AppColors.surfaceMuted(context),
                                  child: Icon(
                                    Icons.broken_image_rounded,
                                    size: 28,
                                    color: AppColors.secondaryLabel(context),
                                  ),
                                ),
                          );
                        },
                      ),
                      Positioned(
                        top: 8,
                        left: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            gradient: AppTokens.accentGradient,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            encrypt ? '混淆' : '解密',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 9, 12, 11),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.algorithm.displayName,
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
                        formatHistoryTime(entry.createdAt),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.secondaryLabel(context),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openDetail(HistoryEntry entry) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => _HistoryDetailPage(
          entry: entry,
          store: _store,
          onLoad: widget.onLoad,
        ),
      ),
    );
    await _reload();
  }
}

/// Relative-ish timestamp for history cards and detail.
String formatHistoryTime(DateTime time, {DateTime? now}) {
  final reference = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final clock = '${two(time.hour)}:${two(time.minute)}';
  final today = DateTime(reference.year, reference.month, reference.day);
  final day = DateTime(time.year, time.month, time.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天 $clock';
  if (diff == 1) return '昨天 $clock';
  if (time.year == reference.year) {
    return '${time.month}月${time.day}日 $clock';
  }
  return '${time.year}-${two(time.month)}-${two(time.day)} $clock';
}

class _HistoryDetailPage extends StatefulWidget {
  const _HistoryDetailPage({
    required this.entry,
    required this.store,
    required this.onLoad,
  });

  final HistoryEntry entry;
  final HistoryStore store;
  final Future<void> Function(HistoryEntry entry) onLoad;

  @override
  State<_HistoryDetailPage> createState() => _HistoryDetailPageState();
}

class _HistoryDetailPageState extends State<_HistoryDetailPage> {
  bool _showOriginal = false;
  Uint8List? _sourceBytes;
  Uint8List? _resultBytes;
  bool _busy = false;

  HistoryEntry get _entry => widget.entry;

  @override
  void initState() {
    super.initState();
    _loadBytes();
  }

  Future<void> _loadBytes() async {
    try {
      final source = await widget.store.readSource(_entry);
      final result = await widget.store.readResult(_entry);
      if (mounted) {
        setState(() {
          _sourceBytes = source;
          _resultBytes = result;
        });
      }
    } catch (_) {
      if (mounted) _showMessage('读取历史图片失败，文件可能已被清理');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _saveToAlbum() async {
    final bytes = _resultBytes;
    if (bytes == null) return;
    try {
      await Gal.putImageBytes(
        bytes,
        name: _entry.resultName.replaceAll('.png', ''),
      );
      _showMessage('已保存到相册');
    } on GalException catch (e) {
      _showMessage('保存到相册失败：${e.type.message}');
    } catch (e) {
      _showMessage('保存到相册失败：$e');
    }
  }

  Future<void> _share() async {
    final bytes = _resultBytes;
    if (bytes == null) return;
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile.fromData(bytes, mimeType: 'image/png')],
          fileNameOverrides: [_entry.resultName],
          text: _entry.mode == ProcessMode.encrypt
              ? '混淆图（PNG，请以原图/文件方式无损发送，二次压缩将无法还原）'
              : '还原图',
        ),
      );
    } catch (e) {
      _showMessage('分享失败：$e');
    }
  }

  Future<void> _loadToStage() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onLoad(_entry);
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (e) {
      _showMessage('载入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmDelete() async {
    final confirmed = await showGlassSheet<bool>(
      context: context,
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '删除这条历史？',
            style: Theme.of(sheetContext).textTheme.headlineSmall,
          ),
          const SizedBox(height: AppTokens.spaceMd),
          Text(
            '将删除本机保存的原图与结果图，此操作不可恢复。',
            style: Theme.of(sheetContext).textTheme.bodyMedium
                ?.copyWith(color: AppColors.secondaryLabel(sheetContext)),
          ),
          const SizedBox(height: AppTokens.spaceXl),
          Pressable(
            child: GestureDetector(
              onTap: () => Navigator.of(sheetContext).pop(true),
              child: Container(
                height: 52,
                decoration: BoxDecoration(
                  color: Theme.of(sheetContext).colorScheme.error,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Center(
                  child: Text(
                    '删除',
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
          const SizedBox(height: AppTokens.spaceSm),
          Pressable(
            child: GestureDetector(
              onTap: () => Navigator.of(sheetContext).pop(false),
              child: Container(
                height: 52,
                decoration: BoxDecoration(
                  gradient: AppTokens.accentGradient,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Center(
                  child: Text(
                    '取消',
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
    if (confirmed != true || !mounted) return;
    await widget.store.delete(_entry.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    final bytes = _showOriginal ? _sourceBytes : _resultBytes;
    final encrypt = _entry.mode == ProcessMode.encrypt;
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
                  40,
                ),
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.surface(context),
                      borderRadius: BorderRadius.circular(
                        AppTokens.radiusStage,
                      ),
                      border: Border.all(color: AppColors.hairline(context)),
                      boxShadow: AppColors.softShadow(context),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        AppTokens.radiusStage,
                      ),
                      child: Stack(
                        children: [
                          AspectRatio(
                            aspectRatio:
                                (_entry.resultWidth > 0 &&
                                            _entry.resultHeight > 0
                                        ? _entry.resultWidth /
                                              _entry.resultHeight
                                        : 4 / 3)
                                    .clamp(0.72, 1.75),
                            child: bytes == null
                                ? const Center(
                                    child: CircularProgressIndicator(),
                                  )
                                : Image.memory(
                                    bytes,
                                    fit: BoxFit.cover,
                                    cacheWidth: 1080,
                                    errorBuilder:
                                        (context, error, stackTrace) =>
                                            ColoredBox(
                                              color: AppColors.surfaceMuted(
                                                context,
                                              ),
                                              child: Icon(
                                                Icons.broken_image_rounded,
                                                size: 40,
                                                color: AppColors.secondaryLabel(
                                                  context,
                                                ),
                                              ),
                                            ),
                                  ),
                          ),
                          Positioned(
                            top: 12,
                            left: 12,
                            child: GlassSurface(
                              capsule: true,
                              padding: const EdgeInsets.all(3),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _segment(context, '结果', !_showOriginal, () {
                                    setState(() => _showOriginal = false);
                                  }),
                                  _segment(context, '原图', _showOriginal, () {
                                    setState(() => _showOriginal = true);
                                  }),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: AppTokens.spaceLg),
                  _metaCard(context, encrypt),
                  const SizedBox(height: AppTokens.spaceLg),
                  Wrap(
                    spacing: AppTokens.spaceSm,
                    runSpacing: AppTokens.spaceSm,
                    children: [
                      _chip(
                        context,
                        icon: Icons.save_alt_rounded,
                        label: '存相册',
                        onTap: _saveToAlbum,
                      ),
                      _chip(
                        context,
                        icon: Icons.share_rounded,
                        label: '分享',
                        onTap: _share,
                      ),
                      _chip(
                        context,
                        icon: Icons.restart_alt_rounded,
                        label: '载入舞台重新处理',
                        onTap: _loadToStage,
                      ),
                      _chip(
                        context,
                        icon: Icons.delete_outline_rounded,
                        label: '删除',
                        destructive: true,
                        onTap: _confirmDelete,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Positioned(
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
                      Pressable(
                        child: GlassSurface(
                          capsule: true,
                          onTap: () => Navigator.of(context).pop(),
                          semanticLabel: '返回',
                          child: SizedBox(
                            width: 52,
                            height: 52,
                            child: Icon(
                              Icons.arrow_back_rounded,
                              size: 22,
                              color: AppColors.label(context),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppTokens.spaceMd),
                      Expanded(
                        child: GlassSurface(
                          capsule: true,
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: SizedBox(
                            height: 52,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                '${encrypt ? '混淆' : '解密'} · '
                                '${_entry.algorithm.displayName}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.label(context),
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
            ),
          ),
        ],
      ),
    );
  }

  Widget _segment(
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

  Widget _metaCard(BuildContext context, bool encrypt) {
    final rows = <(String, String)>[
      ('模式', encrypt ? '混淆生图' : '解密还原'),
      ('算法', _entry.algorithm.displayName),
      ('参数', _entry.keyLabel),
      (
        '原图',
        '${_entry.sourceName} · '
            '${_entry.sourceWidth}×${_entry.sourceHeight}',
      ),
      ('结果', '${_entry.resultWidth}×${_entry.resultHeight} PNG'),
      ('时间', formatHistoryTime(_entry.createdAt)),
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surface(context),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.hairline(context)),
      ),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(
                children: [
                  SizedBox(
                    width: 52,
                    child: Text(
                      rows[i].$1,
                      style: TextStyle(
                        fontSize: 13,
                        color: AppColors.secondaryLabel(context),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      rows[i].$2,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.label(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (i < rows.length - 1)
              Divider(height: 1, color: AppColors.hairline(context)),
          ],
        ],
      ),
    );
  }

  Widget _chip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool destructive = false,
  }) {
    final color = destructive
        ? Theme.of(context).colorScheme.error
        : AppColors.label(context);
    return Pressable(
      child: GlassSurface(
        capsule: true,
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
