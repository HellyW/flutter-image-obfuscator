import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import 'glass.dart';

/// Glass bottom-sheet shell shared by the source picker, the about
/// sheet and confirmations. The sheet animation is shortened so the
/// sheet feels like it answers the tap immediately.
Future<T?> showGlassSheet<T>({
  required BuildContext context,
  required Widget Function(BuildContext sheetContext) builder,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    sheetAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 220),
      reverseDuration: Duration(milliseconds: 180),
    ),
    builder: (sheetContext) => SafeArea(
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
                    color: AppColors.secondaryLabel(sheetContext)
                        .withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: AppTokens.spaceLg),
              builder(sheetContext),
            ],
          ),
        ),
      ),
    ),
  );
}

/// About / usage notes, reached from the history page header.
void showAboutSheet(BuildContext context) {
  showGlassSheet<void>(
    context: context,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('关于混淆图', style: theme.textTheme.headlineSmall),
          const SizedBox(height: AppTokens.spaceMd),
          Text(
            '点图片即可选图（相册 / 文件 / 最新截屏 / 剪贴板），'
            '像素按规则打乱生成混淆图，同算法同密钥逐像素还原。'
            '全部本地处理，完全离线，不走网络。\n\n'
            '• 自动识别：解密时选「自动识别」卡，不用知道对方的算法与密钥，'
            'App 会试遍常用参数并按自然度排序，候选可切换。\n'
            '• 预设与口令：常用参数可存为预设一键套用，上次参数会自动恢复；'
            '参数口令包含密钥明文，只发给信任的人。\n'
            '• 历史记录：App 内处理的结果会自动存入本机历史'
            '（右上角时钟按钮），最多保留 100 条 / 200 MB，'
            '超限自动清理最旧的；历史只存在这台设备上，'
            '可随时在历史页清空。快捷指令后台处理的结果不入历史。\n'
            '• 抗转发：大块瓦片打乱 + 定位边框，扛微信压缩/缩放/小裁剪，'
            '参数藏边框里、对方免输口令；混淆强度弱于像素级，边框显眼。\n'
            '• 隐写封面 / 幻影坦克：首页两个入口；隐写仅限 PNG 原图直传，'
            '压缩即毁；幻影坦克白底/黑底双显，只能灰度。\n'
            '• 必须无损传递：通用格式输出 PNG，发送时请用原图 / 文件方式；'
            '二次压缩、截图、转码都会破坏还原（抗转发除外）。\n'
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
      );
    },
  );
}
