import 'dart:async';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../obfuscation/obfuscation.dart';
import '../services/history_store.dart';
import '../services/processor.dart';
import '../services/sensitive_detector.dart';
import '../theme/app_theme.dart';
import '../widgets/about_sheet.dart';
import '../widgets/compare_slider.dart';
import '../widgets/glass.dart';

/// 智能打码： on-device detection (Vision / ML Kit bundled models)
/// finds faces, text and barcodes; the user confirms / adjusts the
/// regions, then only those rectangles are scrambled (reversible,
/// token-restorable) or mosaicked / blurred (irreversible).
/// Detection is a helper, not a guarantee — plate / ID hits are
/// labelled 疑似 and every region is user-confirmed, with manual
/// drag-to-add as the fallback when detection finds nothing.
class RedactPage extends StatefulWidget {
  const RedactPage({super.key});

  @override
  State<RedactPage> createState() => _RedactPageState();
}

class _RedactPageState extends State<RedactPage> {
  bool _restoreMode = false;
  Uint8List? _sourceBytes;
  String _sourceName = 'image.png';
  int _sourceWidth = 0;
  int _sourceHeight = 0;
  List<SensitiveRegion> _regions = const [];
  bool _detecting = false;
  String? _detectNote;
  RedactMethod _method = RedactMethod.reversible;
  double _expand = 0.15;
  final _keyController = TextEditingController(text: '0.666');
  final _tokenController = TextEditingController();
  bool _busy = false;
  Uint8List? _result;
  String _resultNote = '';
  String? _resultToken;

  // Manual drag-to-add state (normalised coordinates).
  Offset? _dragStart;
  Offset? _dragCurrent;

  @override
  void dispose() {
    _keyController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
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
    if (source == null || !mounted) return;
    Uint8List? bytes;
    var name = 'image.png';
    if (source == 'album') {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
      );
      if (picked == null) return;
      name = picked.name;
      bytes = await picked.readAsBytes();
    } else {
      final files = await FilePicker.pickFiles(type: FileType.image);
      final file = files.firstOrNull;
      if (file == null) return;
      name = file.name;
      bytes = await file.readAsBytes();
    }
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    if (!mounted) return;
    setState(() {
      _sourceBytes = bytes;
      _sourceName = name;
      _sourceWidth = frame.image.width;
      _sourceHeight = frame.image.height;
      _regions = const [];
      _result = null;
      _resultToken = null;
      _detectNote = null;
    });
    if (!_restoreMode) unawaited(_detect());
  }

  Future<void> _detect() async {
    final bytes = _sourceBytes;
    if (bytes == null) return;
    setState(() => _detecting = true);
    try {
      final found = await SensitiveDetector.detect(bytes);
      if (!mounted) return;
      setState(() {
        _regions = found;
        _detectNote = found.isEmpty
            ? '未自动识别到敏感区域，可在图上拖动手动框选。'
            : '识别到 ${found.length} 处区域，点按框可启用/停用，'
                  '拖动空白处可手动补框。识别仅供参考，请逐一核对。';
      });
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _detectNote = e.code == 'UNSUPPORTED'
            ? '当前平台不支持自动识别，请在图上拖动手动框选。'
            : '自动识别失败（${e.message ?? e.code}），可手动框选。';
      });
    } catch (_) {
      if (mounted) {
        setState(() => _detectNote = '自动识别失败，可手动框选。');
      }
    } finally {
      if (mounted) setState(() => _detecting = false);
    }
  }

  List<SensitiveRegion> get _effectiveRegions => [
    for (final region in _regions) region.expanded(_expand),
  ];

  Future<void> _run() async {
    final bytes = _sourceBytes;
    if (bytes == null) return;
    setState(() => _busy = true);
    try {
      if (_restoreMode) {
        final token = decodeRedactToken(_tokenController.text);
        if (token == null) {
          _toast('口令无效，请粘贴完整的 IMGRED1 口令');
          return;
        }
        if (token.sourceWidth != 0 &&
            (token.sourceWidth != _sourceWidth ||
                token.sourceHeight != _sourceHeight)) {
          _toast(
            '图片尺寸与口令记录不一致（${token.sourceWidth}×'
            '${token.sourceHeight}），图可能被压缩/缩放，'
            '还原结果可能不正确',
          );
        }
        final result = await redactInIsolate(
          RedactRequest(
            sourceBytes: bytes,
            regions: token.regions,
            method: RedactMethod.reversible,
            key: token.key,
            restore: true,
          ),
        );
        if (!mounted) return;
        setState(() {
          _result = result.pngBytes;
          _resultNote = '已按口令还原 ${token.regions.length} 处区域。';
          _resultToken = null;
        });
        unawaited(
          _recordHistory(result.pngBytes, ProcessMode.decrypt, '智能打码还原'),
        );
      } else {
        final regions = _effectiveRegions;
        if (!regions.any((r) => r.enabled)) {
          _toast('请至少启用一处区域');
          return;
        }
        final key = _keyController.text;
        final result = await redactInIsolate(
          RedactRequest(
            sourceBytes: bytes,
            regions: regions,
            method: _method,
            key: key,
            restore: false,
          ),
        );
        if (!mounted) return;
        final count = regions.where((r) => r.enabled).length;
        setState(() {
          _result = result.pngBytes;
          _resultNote = _method.restorable
              ? '已可逆混淆 $count 处区域，其余像素原样。'
                    '还原需口令且图片须无损传输（原图/文件发送）。'
              : '已${_method.displayName} $count 处区域，不可还原。';
          _resultToken = _method.restorable
              ? encodeRedactToken(
                  regions: regions,
                  key: key,
                  sourceWidth: _sourceWidth,
                  sourceHeight: _sourceHeight,
                )
              : null;
        });
        unawaited(
          _recordHistory(
            result.pngBytes,
            ProcessMode.encrypt,
            '智能打码 · ${_method.displayName}',
          ),
        );
      }
    } catch (e) {
      if (mounted) _toast('处理失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recordHistory(
    Uint8List resultBytes,
    ProcessMode mode,
    String note,
  ) async {
    try {
      await HistoryStore().add(
        mode: mode,
        // Placeholder algorithm; the note is what history displays.
        algorithm: ObfuscationAlgorithm.perPixel,
        options: ObfuscationOptions(stringKey: _keyController.text),
        sourceName: _sourceName,
        sourceBytes: _sourceBytes!,
        resultBytes: resultBytes,
        sourceWidth: _sourceWidth,
        sourceHeight: _sourceHeight,
        resultWidth: _sourceWidth,
        resultHeight: _sourceHeight,
        note: note,
      );
    } catch (_) {
      // History is best-effort; never fail the main flow for it.
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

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
                    '本地识别人脸、文字、二维码，逐一确认后只打码敏感区域，'
                    '其余原样。可逆混淆可用口令还原；马赛克/模糊不可逆。'
                    '车牌、证件号为文字规则推测（标「疑似」），请核对。',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: AppColors.secondaryLabel(context),
                    ),
                  ),
                  const SizedBox(height: AppTokens.spaceLg),
                  Row(
                    children: [
                      Expanded(
                        child: _chip(
                          '智能打码',
                          !_restoreMode,
                          () => setState(() {
                            _restoreMode = false;
                            _result = null;
                          }),
                        ),
                      ),
                      const SizedBox(width: AppTokens.spaceMd),
                      Expanded(
                        child: _chip(
                          '口令还原',
                          _restoreMode,
                          () => setState(() {
                            _restoreMode = true;
                            _result = null;
                          }),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppTokens.spaceLg),
                  _stage(context),
                  if (_detecting) ...[
                    const SizedBox(height: AppTokens.spaceMd),
                    const Row(
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        SizedBox(width: 8),
                        Text('本地识别中…'),
                      ],
                    ),
                  ],
                  if (_detectNote != null && !_restoreMode) ...[
                    const SizedBox(height: AppTokens.spaceMd),
                    Text(
                      _detectNote!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: AppColors.secondaryLabel(context),
                      ),
                    ),
                  ],
                  if (!_restoreMode && _sourceBytes != null) ...[
                    const SizedBox(height: AppTokens.spaceLg),
                    _regionList(context),
                    const SizedBox(height: AppTokens.spaceLg),
                    _methodRow(context),
                  ],
                  if (_restoreMode) ...[
                    const SizedBox(height: AppTokens.spaceLg),
                    GlassSurface(
                      radius: AppTokens.radiusCard,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 6,
                      ),
                      child: TextField(
                        controller: _tokenController,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          hintText: '粘贴 IMGRED1 口令（可含整段聊天文字）',
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: AppTokens.spaceLg),
                  _primaryButton(context),
                  if (_result != null) ...[
                    const SizedBox(height: AppTokens.spaceLg),
                    CompareSlider(
                      originalBytes: _sourceBytes!,
                      resultBytes: _result!,
                      originalLabel: _restoreMode ? '打码图' : '原图',
                      resultLabel: _restoreMode ? '还原图' : '打码图',
                    ),
                    const SizedBox(height: AppTokens.spaceMd),
                    Text(
                      _resultNote,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: AppColors.secondaryLabel(context),
                      ),
                    ),
                    if (_resultToken != null) ...[
                      const SizedBox(height: AppTokens.spaceMd),
                      GlassSurface(
                        radius: AppTokens.radiusCard,
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              '还原口令（含密钥明文，只发给信任的人）',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            SelectableText(
                              _resultToken!,
                              style: const TextStyle(
                                fontSize: 11,
                                fontFamily: 'monospace',
                              ),
                            ),
                            const SizedBox(height: 10),
                            _actionChip(
                              Icons.copy_rounded,
                              '复制口令',
                              () async {
                                await Clipboard.setData(
                                  ClipboardData(text: _resultToken!),
                                );
                                if (mounted) _toast('口令已复制');
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: AppTokens.spaceMd),
                    Row(
                      children: [
                        Expanded(
                          child: _actionChip(
                            Icons.save_alt_rounded,
                            '存相册',
                            () async {
                              try {
                                await Gal.putImageBytes(
                                  _result!,
                                  name: _restoreMode
                                      ? 'redact_restored'
                                      : 'redacted',
                                );
                                if (mounted) _toast('已保存到相册');
                              } catch (e) {
                                if (mounted) _toast('保存失败：$e');
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: AppTokens.spaceMd),
                        Expanded(
                          child: _actionChip(
                            Icons.ios_share_rounded,
                            '分享',
                            () async {
                              try {
                                await SharePlus.instance.share(
                                  ShareParams(
                                    files: [
                                      XFile.fromData(
                                        _result!,
                                        mimeType: 'image/png',
                                      ),
                                    ],
                                    fileNameOverrides: const ['redacted.png'],
                                    text: _method.restorable && !_restoreMode
                                        ? 'PNG 图片，请以原图/文件方式无损发送'
                                        : null,
                                  ),
                                );
                              } catch (e) {
                                if (mounted) _toast('分享失败：$e');
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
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
                            '智能打码',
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

  Widget _stage(BuildContext context) {
    if (_sourceBytes == null) {
      return Pressable(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _pick,
          child: Container(
            height: 220,
            decoration: BoxDecoration(
              color: AppColors.surface(context),
              borderRadius: BorderRadius.circular(AppTokens.radiusStage),
              border: Border.all(color: AppColors.hairline(context)),
              boxShadow: AppColors.softShadow(context),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.face_retouching_natural_rounded,
                  size: 36,
                  color: AppColors.secondaryLabel(context),
                ),
                const SizedBox(height: AppTokens.spaceSm),
                Text(
                  _restoreMode ? '选择打码图' : '选择要打码的图片',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.label(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _restoreMode ? '再粘贴口令还原局部' : '自动识别人脸 / 文字 / 二维码',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.secondaryLabel(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final aspect = _sourceHeight == 0
        ? 1.0
        : _sourceWidth / _sourceHeight;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface(context),
            borderRadius: BorderRadius.circular(AppTokens.radiusStage),
            border: Border.all(color: AppColors.hairline(context)),
            boxShadow: AppColors.softShadow(context),
          ),
          clipBehavior: Clip.antiAlias,
          child: AspectRatio(
            aspectRatio: aspect.clamp(0.4, 2.5),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final size = constraints.biggest;
                // Image is contain-fitted inside the aspect box; when
                // the aspect was clamped there may be letterboxing,
                // so compute the actual image rect.
                final imageAspect = _sourceWidth / _sourceHeight;
                var imageW = size.width;
                var imageH = imageW / imageAspect;
                if (imageH > size.height) {
                  imageH = size.height;
                  imageW = imageH * imageAspect;
                }
                final origin = Offset(
                  (size.width - imageW) / 2,
                  (size.height - imageH) / 2,
                );
                Offset toNormalised(Offset local) => Offset(
                  ((local.dx - origin.dx) / imageW).clamp(0.0, 1.0),
                  ((local.dy - origin.dy) / imageH).clamp(0.0, 1.0),
                );
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: _restoreMode
                      ? null
                      : (details) {
                          final point = toNormalised(details.localPosition);
                          // Toggle the topmost region containing the tap.
                          for (var i = _regions.length - 1; i >= 0; i--) {
                            final r = _regions[i].expanded(_expand);
                            if (point.dx >= r.left &&
                                point.dx <= r.right &&
                                point.dy >= r.top &&
                                point.dy <= r.bottom) {
                              setState(() {
                                _regions = [
                                  for (var j = 0; j < _regions.length; j++)
                                    j == i
                                        ? _regions[j].copyWith(
                                            enabled: !_regions[j].enabled,
                                          )
                                        : _regions[j],
                                ];
                                _result = null;
                              });
                              return;
                            }
                          }
                        },
                  onPanStart: _restoreMode
                      ? null
                      : (details) => setState(() {
                          _dragStart = toNormalised(details.localPosition);
                          _dragCurrent = _dragStart;
                        }),
                  onPanUpdate: _restoreMode
                      ? null
                      : (details) => setState(
                          () => _dragCurrent = toNormalised(
                            details.localPosition,
                          ),
                        ),
                  onPanEnd: _restoreMode
                      ? null
                      : (_) {
                          final start = _dragStart;
                          final end = _dragCurrent;
                          setState(() {
                            _dragStart = null;
                            _dragCurrent = null;
                          });
                          if (start == null || end == null) return;
                          final left = start.dx < end.dx
                              ? start.dx
                              : end.dx;
                          final top = start.dy < end.dy ? start.dy : end.dy;
                          final width = (end.dx - start.dx).abs();
                          final height = (end.dy - start.dy).abs();
                          // Ignore accidental tiny drags (taps).
                          if (width < 0.02 || height < 0.02) return;
                          setState(() {
                            _regions = [
                              ..._regions,
                              SensitiveRegion(
                                kind: RegionKind.manual,
                                left: left,
                                top: top,
                                width: width,
                                height: height,
                              ),
                            ];
                            _result = null;
                          });
                        },
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.memory(_sourceBytes!, fit: BoxFit.contain),
                      if (!_restoreMode)
                        CustomPaint(
                          painter: _RegionPainter(
                            regions: _effectiveRegions,
                            origin: origin,
                            imageSize: Size(imageW, imageH),
                            dragStart: _dragStart,
                            dragCurrent: _dragCurrent,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        const SizedBox(height: AppTokens.spaceSm),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _pick,
            icon: const Icon(Icons.swap_horiz_rounded, size: 18),
            label: const Text('换一张'),
          ),
        ),
      ],
    );
  }

  Widget _regionList(BuildContext context) {
    if (_regions.isEmpty) {
      return Text(
        '暂无区域：在图上拖动即可手动框选敏感部位。',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: AppColors.secondaryLabel(context),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _regions.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GlassSurface(
              radius: AppTokens.radiusCard,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              child: Row(
                children: [
                  Checkbox(
                    value: _regions[i].enabled,
                    onChanged: (value) => setState(() {
                      _regions = [
                        for (var j = 0; j < _regions.length; j++)
                          j == i
                              ? _regions[j].copyWith(enabled: value ?? true)
                              : _regions[j],
                      ];
                      _result = null;
                    }),
                  ),
                  Expanded(
                    child: Text(
                      '${_regions[i].kind.displayName}'
                      '${_regions[i].label == null ? '' : ' · ${_maskLabel(_regions[i].label!)}'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline_rounded, size: 20),
                    tooltip: '删除区域',
                    onPressed: () => setState(() {
                      _regions = [
                        for (var j = 0; j < _regions.length; j++)
                          if (j != i) _regions[j],
                      ];
                      _result = null;
                    }),
                  ),
                ],
              ),
            ),
          ),
        Row(
          children: [
            const Text('区域扩边', style: TextStyle(fontSize: 13)),
            Expanded(
              child: Slider(
                value: _expand,
                min: 0,
                max: 0.5,
                divisions: 10,
                label: '${(_expand * 100).round()}%',
                onChanged: (value) => setState(() {
                  _expand = value;
                  _result = null;
                }),
              ),
            ),
            Text('${(_expand * 100).round()}%'),
          ],
        ),
      ],
    );
  }

  /// Never echo a full recognised sensitive string back in the list.
  String _maskLabel(String label) {
    final compact = label.replaceAll('\n', ' ');
    if (compact.length <= 4) return compact;
    return '${compact.substring(0, 2)}…${compact.substring(compact.length - 2)}';
  }

  Widget _methodRow(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            for (final method in RedactMethod.values) ...[
              Expanded(
                child: _chip(
                  method.displayName,
                  _method == method,
                  () => setState(() {
                    _method = method;
                    _result = null;
                  }),
                ),
              ),
              if (method != RedactMethod.values.last)
                const SizedBox(width: AppTokens.spaceMd),
            ],
          ],
        ),
        if (_method.restorable) ...[
          const SizedBox(height: AppTokens.spaceMd),
          GlassSurface(
            radius: AppTokens.radiusCard,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                const Icon(Icons.key_rounded, size: 19),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _keyController,
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      hintText: '密钥（任意字符串）',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) {
    return Pressable(
      child: GlassSurface(
        capsule: true,
        semanticLabel: label,
        onTap: onTap,
        tint: selected ? AppTokens.accent.withValues(alpha: 0.22) : null,
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
            color: AppColors.label(context),
          ),
        ),
      ),
    );
  }

  Widget _actionChip(IconData icon, String label, VoidCallback onTap) {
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

  Widget _primaryButton(BuildContext context) {
    final enabled = _sourceBytes != null && !_busy && !_detecting;
    return Pressable(
      enabled: enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled
            ? () {
                HapticFeedback.mediumImpact();
                unawaited(_run());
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
            child: _busy
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: Colors.white,
                    ),
                  )
                : Text(
                    _restoreMode ? '还原局部' : '开始打码',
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

class _RegionPainter extends CustomPainter {
  const _RegionPainter({
    required this.regions,
    required this.origin,
    required this.imageSize,
    required this.dragStart,
    required this.dragCurrent,
  });

  final List<SensitiveRegion> regions;
  final Offset origin;
  final Size imageSize;
  final Offset? dragStart;
  final Offset? dragCurrent;

  @override
  void paint(Canvas canvas, Size size) {
    for (final region in regions) {
      final rect = Rect.fromLTWH(
        origin.dx + region.left * imageSize.width,
        origin.dy + region.top * imageSize.height,
        region.width * imageSize.width,
        region.height * imageSize.height,
      );
      final color = region.enabled
          ? const Color(0xFFFF3B30)
          : const Color(0xFF8E8E93);
      canvas.drawRect(
        rect,
        Paint()
          ..color = color.withValues(alpha: region.enabled ? 0.16 : 0.06),
      );
      canvas.drawRect(
        rect,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      final label = TextPainter(
        text: TextSpan(
          text: region.kind.displayName,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final labelRect = Rect.fromLTWH(
        rect.left,
        rect.top - label.height - 4 < origin.dy
            ? rect.top
            : rect.top - label.height - 4,
        label.width + 10,
        label.height + 4,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(labelRect, const Radius.circular(4)),
        Paint()..color = color,
      );
      label.paint(canvas, labelRect.topLeft + const Offset(5, 2));
    }
    final start = dragStart;
    final current = dragCurrent;
    if (start != null && current != null) {
      final rect = Rect.fromPoints(
        origin + Offset(start.dx * imageSize.width, start.dy * imageSize.height),
        origin +
            Offset(current.dx * imageSize.width, current.dy * imageSize.height),
      );
      canvas.drawRect(
        rect,
        Paint()..color = AppTokens.accent.withValues(alpha: 0.18),
      );
      canvas.drawRect(
        rect,
        Paint()
          ..color = AppTokens.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_RegionPainter oldDelegate) =>
      oldDelegate.regions != regions ||
      oldDelegate.dragStart != dragStart ||
      oldDelegate.dragCurrent != dragCurrent ||
      oldDelegate.imageSize != imageSize;
}
