import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../services/processor.dart';
import '../theme/app_theme.dart';
import '../widgets/about_sheet.dart';
import '../widgets/glass.dart';

/// Independent playground tools: LSB stego cover and phantom tank.
/// Kept off the main stage so the home screen stays simple; both
/// pages share the pick / process / save-share scaffolding below.

typedef _Picked = ({String name, Uint8List bytes});

Future<_Picked?> _pickImage(BuildContext context) async {
  final source = await showGlassSheet<String>(
    context: context,
    builder: (sheetContext) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (value, icon, label) in const [
          ('album', Icons.photo_library_rounded, '从相册选择'),
          ('files', Icons.folder_open_rounded, '从文件选择'),
        ])
          ListTile(
            leading: Icon(icon),
            title: Text(label),
            onTap: () => Navigator.of(sheetContext).pop(value),
          ),
      ],
    ),
  );
  if (source == null) return null;
  if (source == 'album') {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null) return null;
    return (name: picked.name, bytes: await picked.readAsBytes());
  }
  final files = await FilePicker.pickFiles(type: FileType.image);
  final file = files.firstOrNull;
  if (file == null) return null;
  return (name: file.name, bytes: await file.readAsBytes());
}

class _PlaygroundScaffold extends StatelessWidget {
  const _PlaygroundScaffold({
    required this.title,
    required this.subtitle,
    required this.children,
  });

  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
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
                  48,
                ),
                children: [
                  Text(
                    subtitle,
                    style: Theme.of(context).textTheme.bodyMedium
                        ?.copyWith(color: AppColors.secondaryLabel(context)),
                  ),
                  const SizedBox(height: AppTokens.spaceLg),
                  ...children,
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
                          semanticLabel: '返回',
                          onTap: () => Navigator.of(context).pop(),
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
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 15,
                          ),
                          child: Text(
                            title,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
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
          ),
        ],
      ),
    );
  }
}

/// One image slot: dashed-feel glass card, tap to pick, shows the
/// picked image with its label.
class _PickSlot extends StatelessWidget {
  const _PickSlot({
    required this.label,
    required this.hint,
    required this.picked,
    required this.onTap,
  });

  final String label;
  final String hint;
  final _Picked? picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 168,
          decoration: BoxDecoration(
            color: AppColors.surface(context),
            borderRadius: BorderRadius.circular(AppTokens.radiusStage),
            border: Border.all(color: AppColors.hairline(context)),
            boxShadow: AppColors.softShadow(context),
          ),
          clipBehavior: Clip.antiAlias,
          child: picked == null
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.add_photo_alternate_rounded,
                      size: 34,
                      color: AppColors.secondaryLabel(context),
                    ),
                    const SizedBox(height: AppTokens.spaceSm),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.label(context),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hint,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.secondaryLabel(context),
                      ),
                    ),
                  ],
                )
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.memory(picked!.bytes, fit: BoxFit.cover),
                    Positioned(
                      left: 12,
                      bottom: 12,
                      child: GlassSurface(
                        capsule: true,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Text(
                          '$label · ${picked!.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppColors.label(context),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _PrimaryAction extends StatelessWidget {
  const _PrimaryAction({
    required this.label,
    required this.busy,
    required this.onTap,
  });

  final String label;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null && !busy;
    return Pressable(
      enabled: enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled
            ? () {
                HapticFeedback.mediumImpact();
                onTap!();
              }
            : null,
        child: AnimatedOpacity(
          opacity: enabled ? 1 : 0.45,
          duration: AppTokens.motionFast,
          child: Container(
            height: 56,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              gradient: AppTokens.accentGradient,
              borderRadius: BorderRadius.circular(999),
              boxShadow: [
                BoxShadow(
                  color: AppTokens.accent.withValues(alpha: 0.35),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: busy
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: Colors.white,
                    ),
                  )
                : Text(
                    label,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({
    required this.pngBytes,
    required this.fileName,
    required this.note,
    this.previewBackground,
  });

  final Uint8List pngBytes;
  final String fileName;
  final String note;

  /// Phantom preview: composite over white/black to show the effect.
  final Color? previewBackground;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: BoxDecoration(
            color: previewBackground ?? AppColors.surface(context),
            borderRadius: BorderRadius.circular(AppTokens.radiusStage),
            border: Border.all(color: AppColors.hairline(context)),
            boxShadow: AppColors.softShadow(context),
          ),
          clipBehavior: Clip.antiAlias,
          child: Image.memory(pngBytes, fit: BoxFit.contain),
        ),
        const SizedBox(height: AppTokens.spaceMd),
        Text(
          note,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: AppColors.secondaryLabel(context)),
        ),
        const SizedBox(height: AppTokens.spaceMd),
        Row(
          children: [
            Expanded(
              child: _ActionChip(
                icon: Icons.save_alt_rounded,
                label: '存相册',
                onTap: () async {
                  try {
                    await Gal.putImageBytes(
                      pngBytes,
                      name: fileName.replaceAll('.png', ''),
                    );
                    if (context.mounted) _toast(context, '已保存到相册');
                  } catch (e) {
                    if (context.mounted) _toast(context, '保存失败：$e');
                  }
                },
              ),
            ),
            const SizedBox(width: AppTokens.spaceMd),
            Expanded(
              child: _ActionChip(
                icon: Icons.ios_share_rounded,
                label: '分享',
                onTap: () async {
                  try {
                    await SharePlus.instance.share(
                      ShareParams(
                        files: [
                          XFile.fromData(pngBytes, mimeType: 'image/png'),
                        ],
                        fileNameOverrides: [fileName],
                        text: 'PNG 图片，请以原图/文件方式无损发送',
                      ),
                    );
                  } catch (e) {
                    if (context.mounted) _toast(context, '分享失败：$e');
                  }
                },
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ActionChip extends StatelessWidget {
  const _ActionChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      child: GlassSurface(
        capsule: true,
        onTap: onTap,
        padding: const EdgeInsets.symmetric(vertical: 13),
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
    );
  }
}

void _toast(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(2)} MB';
}

// ---------------------------------------------------------------------------
// LSB stego cover
// ---------------------------------------------------------------------------

class StegoPage extends StatefulWidget {
  const StegoPage({super.key});

  @override
  State<StegoPage> createState() => _StegoPageState();
}

class _StegoPageState extends State<StegoPage> {
  bool _extractMode = false;
  _Picked? _cover;
  _Picked? _secret;
  bool _tomatoFirst = false;
  bool _busy = false;
  Uint8List? _result;
  String _resultNote = '';
  String _resultName = 'stego.png';

  Future<void> _pick(bool cover) async {
    final picked = await _pickImage(context);
    if (picked == null || !mounted) return;
    setState(() {
      if (cover) {
        _cover = picked;
      } else {
        _secret = picked;
      }
      _result = null;
    });
  }

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      if (_extractMode) {
        final result = await stegoExtractInIsolate(_cover!.bytes);
        if (!mounted) return;
        setState(() {
          _result = result.pngBytes;
          _resultName = 'hidden_restored.png';
          _resultNote =
              '已提取隐藏图 ${result.width}×${result.height}'
              '${result.wasTomato ? '（藏前做过小番茄混淆，已自动还原）' : ''}';
        });
      } else {
        final result = await stegoEmbedInIsolate(
          StegoEmbedRequest(
            coverBytes: _cover!.bytes,
            secretBytes: _secret!.bytes,
            tomatoFirst: _tomatoFirst,
          ),
        );
        if (!mounted) return;
        setState(() {
          _result = result.pngBytes;
          _resultName = 'stego_cover.png';
          _resultNote =
              '封面 ${result.width}×${result.height}，容量 '
              '${_formatBytes(result.capacityBytes)}，已藏 '
              '${_formatBytes(result.payloadBytes)}'
              '${result.payloadIsJpeg ? '（隐藏图已压缩为 JPEG 以装下，提取为压缩后画质）' : ''}。'
              '必须以 PNG 原图/文件直传，聊天软件普通发图压缩后隐藏内容即毁。';
        });
      }
    } catch (e) {
      if (mounted) {
        _toast(context, e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canRun = _extractMode
        ? _cover != null
        : _cover != null && _secret != null;
    return _PlaygroundScaffold(
      title: '隐写封面',
      subtitle:
          '把一张图藏进另一张正常图里，封面肉眼看不出变化。'
          '仅限 PNG 无损直传（原图/文件发送），经聊天软件压缩即毁。',
      children: [
        Row(
          children: [
            Expanded(
              child: _ModeChip(
                label: '藏图',
                selected: !_extractMode,
                onTap: () => setState(() {
                  _extractMode = false;
                  _result = null;
                }),
              ),
            ),
            const SizedBox(width: AppTokens.spaceMd),
            Expanded(
              child: _ModeChip(
                label: '提取',
                selected: _extractMode,
                onTap: () => setState(() {
                  _extractMode = true;
                  _result = null;
                }),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppTokens.spaceLg),
        _PickSlot(
          label: _extractMode ? '选择隐写图' : '选择封面图',
          hint: _extractMode ? '藏有内容的 PNG' : '越大能藏越多（约每像素 3 bit）',
          picked: _cover,
          onTap: () => _pick(true),
        ),
        if (!_extractMode) ...[
          const SizedBox(height: AppTokens.spaceMd),
          _PickSlot(
            label: '选择要藏的图',
            hint: '装不下时会自动压缩画质',
            picked: _secret,
            onTap: () => _pick(false),
          ),
          const SizedBox(height: AppTokens.spaceMd),
          GlassSurface(
            radius: AppTokens.radiusCard,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '藏前先小番茄混淆',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.label(context),
                        ),
                      ),
                      Text(
                        '多一层保护，提取时自动还原',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.secondaryLabel(context),
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: _tomatoFirst,
                  onChanged: (value) => setState(() => _tomatoFirst = value),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: AppTokens.spaceLg),
        _PrimaryAction(
          label: _extractMode ? '提取隐藏图' : '生成隐写封面图',
          busy: _busy,
          onTap: canRun ? _run : null,
        ),
        if (_result != null) ...[
          const SizedBox(height: AppTokens.spaceLg),
          _ResultCard(
            pngBytes: _result!,
            fileName: _resultName,
            note: _resultNote,
          ),
        ],
      ],
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: AnimatedContainer(
          duration: AppTokens.motionFast,
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            gradient: selected ? AppTokens.accentGradient : null,
            color: selected ? null : AppColors.surface(context),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? Colors.transparent
                  : AppColors.hairline(context),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: selected ? Colors.white : AppColors.label(context),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Phantom tank
// ---------------------------------------------------------------------------

class PhantomPage extends StatefulWidget {
  const PhantomPage({super.key});

  @override
  State<PhantomPage> createState() => _PhantomPageState();
}

class _PhantomPageState extends State<PhantomPage> {
  _Picked? _white;
  _Picked? _black;
  bool _busy = false;
  Uint8List? _result;
  bool _previewOnBlack = false;

  Future<void> _pick(bool white) async {
    final picked = await _pickImage(context);
    if (picked == null || !mounted) return;
    setState(() {
      if (white) {
        _white = picked;
      } else {
        _black = picked;
      }
      _result = null;
    });
  }

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      final result = await phantomInIsolate(
        PhantomRequest(whiteBytes: _white!.bytes, blackBytes: _black!.bytes),
      );
      if (!mounted) return;
      setState(() => _result = result.pngBytes);
    } catch (e) {
      if (mounted) _toast(context, '生成失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _PlaygroundScaffold(
      title: '幻影坦克',
      subtitle:
          '两张图合成一张：白底看第一张，黑底看第二张。'
          '只能灰度、对比度各损失一半，怕压缩和平台底色变化，存 PNG 原图发送。',
      children: [
        _PickSlot(
          label: '白底显示的图',
          hint: '在白色背景上看到它',
          picked: _white,
          onTap: () => _pick(true),
        ),
        const SizedBox(height: AppTokens.spaceMd),
        _PickSlot(
          label: '黑底显示的图',
          hint: '在黑色背景上看到它（自动对齐尺寸）',
          picked: _black,
          onTap: () => _pick(false),
        ),
        const SizedBox(height: AppTokens.spaceLg),
        _PrimaryAction(
          label: '生成幻影坦克',
          busy: _busy,
          onTap: _white != null && _black != null ? _run : null,
        ),
        if (_result != null) ...[
          const SizedBox(height: AppTokens.spaceLg),
          Row(
            children: [
              Expanded(
                child: _ModeChip(
                  label: '白底预览',
                  selected: !_previewOnBlack,
                  onTap: () => setState(() => _previewOnBlack = false),
                ),
              ),
              const SizedBox(width: AppTokens.spaceMd),
              Expanded(
                child: _ModeChip(
                  label: '黑底预览',
                  selected: _previewOnBlack,
                  onTap: () => setState(() => _previewOnBlack = true),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.spaceMd),
          _ResultCard(
            pngBytes: _result!,
            fileName: 'phantom_tank.png',
            note:
                '切换上方白/黑底预览确认双显效果。发送时用 PNG 原图，'
                '对方在白底/黑底查看即可看到不同图。',
            previewBackground: _previewOnBlack ? Colors.black : Colors.white,
          ),
        ],
      ],
    );
  }
}
