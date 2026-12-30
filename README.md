# 混淆图（flutter-image-obfuscator）

把图片的像素按规则打乱，生成一张看不出内容的混淆图；用相同算法与密钥即可逐像素还原。
支持批量处理，深浅双模式，中文界面。

> ⚠️ **必须无损传递**：输出为 PNG 无损图。发送时必须以原图 / 文件方式传递；
> 任何二次压缩、截图或转码（例如聊天软件的普通图片发送）都会破坏像素顺序，导致无法还原。
>
> 🔓 **混淆不是加密**：它只能挡住随手一瞥。知道算法与密钥的人都能还原
> （小番茄甚至无需密钥），请勿用于保护敏感内容。

## 功能

- 两种模式：**混淆生图** / **解密还原**
- 点图片舞台选图（相册 / 文件 / 最新截屏 / 剪贴板），可多选批量处理（后台 isolate，不卡界面）
- 六种算法（见下表），与开源库 [ObfuscationUtils](https://github.com/2195517546/ObfuscationUtils)
  的格式逐像素兼容：同算法、同密钥的混淆图可在不同工具间互还原
- 结果可缩放查看、保存到相册、系统分享、另存为文件
- **本地历史缓存**：App 内每次处理自动存入本机（右上角时钟按钮查看），
  含原图/结果图/算法/密钥/时间，可回看对照、再分享、载入舞台重新处理；
  最多保留 100 条 / 200 MB，超限自动清理最旧的，可随时清空。
  历史只存在这台设备上，不联网、不同步；快捷指令后台处理的结果不入历史
  （跨进程共享目录需要 App Group，自签场景下不做）
- 输出统一为 PNG 无损图
- 快捷入口：处理最新截屏、处理剪贴板图片；iOS App Intents（快捷指令/Siri 后台处理）、
  Android 分享接收与长按图标快捷方式（见「快捷指令」章节）
- 界面：极简单屏 + 浮动玻璃控件层（iOS 26+ 真液态玻璃）；算法卡带真实效果预览图
  （合成示例图运行时用各算法默认密钥实际生成）；混淆/解密时图片瓦片飞散打乱 / 旋转归位变幻动画
  iOS 26+ 使用系统原生液态玻璃（UIGlassEffect，跟随 iOS 27 透明度滑杆与
  「降低透明度」设置），Android 与更早 iOS 为同布局的毛玻璃效果

## 算法一览

| 算法 | 密钥 | 尺寸变化 | 说明 |
| --- | --- | --- | --- |
| 小番茄 | 无（可叠加次数，默认 1） | 不变 | 沿 Gilbert 空间填充曲线遍历，循环移位 `round(0.6180339887 × 像素数)`；次数 n 等价于连续做 n 次，一趟完成 |
| PicEncrypt 行列 | 0–1 小数（默认 0.666） | 不变 | Logistic 混沌映射 `x ← 3.9999999·x·(1−x)` 排序得置换，逐行（行间链式传递）再逐列置换 |
| PicEncrypt 行 | 0–1 小数（默认 0.666） | 不变 | 同一列置换作用于每一行 |
| 行像素 | 任意字符串（默认 `0.666`） | 不变 | `MD5(密钥+i)` 派生 Fisher–Yates 置换，逐行按行号错位重排 |
| 逐像素 | 任意字符串（默认 `0.666`） | 不变 | x/y 两组 MD5 派生置换共同决定每个像素的去向 |
| 方块 | 任意字符串（默认 `0.666`） | **补齐到 32 的倍数** | 按 32×32 方块网格打乱；补边区域以原图环绕采样填充，还原后原图位于左上角，可能带补边 |

注意事项：

- 解密必须使用与混淆时**完全相同**的算法与密钥（小数字符串也要一致，如 `0.666` 与 `0.6660`
  数值相同可互通；字符串密钥含空格也算）。
- 方块算法不记录原始尺寸，还原图可能比原图大（补边在右/下），需要时自行裁剪左上角。
- 动图（GIF 等）只处理第一帧；带 EXIF 方向的照片会先按方向摆正再处理。
- 透明通道随像素一起置换，PNG 透明图可完整还原。

## 使用

1. 选择模式（混淆生图 / 解密还原），点图片舞台选图（可多选；已选图后再点舞台可换图/追加）。
2. 在效果预览卡里选择算法，填密钥（小番茄填次数）。
3. 点「生成混淆图 / 还原图片」，看瓦片变幻动画落位（点按可跳过）。
4. 结果可查看、存相册、分享或另存文件。批量时可全部存相册 / 全部分享。

## 快捷指令

先说清边界：**App 不能静默截取其他 App 的屏幕**（iOS/Android 都不允许）。
正确路线是先用系统方式截屏，再把截屏喂给混淆图处理。下面三条路线按自动化程度排列。

### iOS 27：截屏自动化（主路线，全自动）

iOS 27 的快捷指令新增了「截屏保存时」自动化触发器，配合本 App 的
「混淆图片 / 解密图片」App Intent（后台处理、不打开 App、返回 PNG 文件），
可以做到截屏即自动混淆：

1. 打开「快捷指令」App → 底部「自动化」→ 右上角「+」→ 选择「截屏保存时」
   （触发条件按需选「立即运行」，不要勾「运行前询问」，才能全自动）。
2. 添加动作「获取最新截屏」。
3. 添加动作「混淆图片」（在动作列表里搜「混淆图」或「混淆图片」）：
   图片选上一步的「最新截屏」，算法选你要的（默认小番茄），
   密钥/次数按需填（默认 0.666 / 1 次）。
4. 再接一个去向动作，三选一（也可都加）：
   - 「存入相册」：混淆图自动进相册；
   - 「拷贝到剪贴板」：直接去聊天软件粘贴（注意：粘贴发送可能被压缩，
     要无损请用文件/原图方式发相册里的那张）；
   - 「分享」：手动选发送对象。
5. 保存。之后每次截屏都会自动生成混淆图。

解密同理：把第 3 步换成「解密图片」，算法与密钥必须与混淆时一致。
如果混淆和解密都要自动化，建议只自动化混淆，解密用下面的手动快捷指令，
避免截屏后混淆/解密互相触发。

手动快捷指令（任意 iOS 17+）：新建快捷指令 →「选择照片」→「混淆图片」→「存入相册」，
放到主屏幕或用 Siri 说「用混淆图混淆图片」。App 内也有「处理最新截屏 /
处理剪贴板图片」两个入口，截屏后打开 App 一键载入。

说明：

- App Intents 部署目标 iOS 17+（`@available` 守卫），iOS 27 上优先保证可用；
  截屏自动化触发器是 iOS 27 的系统能力，更早版本只能手动跑快捷指令。
- 本轮没有做 iOS 分享扩展（Share Extension）：自签 IPA 多 target + App Group
  容易出签名问题。替代路线就是上面的截屏自动化 / 最新截屏入口。
- 快捷指令路径的像素处理在 Swift 里独立实现（与 Dart 算法逐像素一致，
  共享 golden 向量对拍）；半透明像素经系统预乘 alpha 可能有 ±1 舍入，
  截屏和普通照片（不透明）不受影响。
- 预留 URL scheme：`imageobfuscator://open?mode=encrypt|decrypt&entry=latestScreenshot|clipboard`，
  快捷指令可用「打开 URL」跳进 App 对应入口。

### Android：分享接收 + 长按快捷方式

- 在相册/文件管理器里选中图片 → 分享 → 选「混淆图」，图片会预载进 App，
  选好算法一键处理（支持多选分享）。
- 长按桌面图标有「混淆最新截屏」「解密剪贴板图片」两个快捷方式。
- App 内「处理最新截屏」从 MediaStore 找最新截屏（需要相册权限，
  拒绝时降级为手动选图）；不同厂商 ROM 的截屏目录命名不一，找不到时请改用选图。

## 本地构建

需要 Flutter stable（开发验证版本 3.50.4）。

```bash
flutter pub get
flutter analyze
flutter test        # 算法单测：六种算法往返还原 + 参考格式 golden 向量
flutter run         # 真机/模拟器调试
flutter build apk --release --build-name=0.0.1 --build-number=1
flutter build ios --release --no-codesign --build-name=0.0.1 --build-number=1
```

版本号规则：功能稳定前为 `0.0.<构建号>`，CI 自动注入（见下）。

## CI / 发布

`.github/workflows/build.yml`：push 到 `master` 触发。

- Android（ubuntu）与 iOS（macos）两个 job 各自先跑 `flutter analyze` + `flutter test`
  作为门禁，通过后才打包；
- 版本号 `0.0.<run_number>` 自动注入（`--build-name` / `--build-number`）；
- 产物 `ImageObfuscator-0.0.<n>-unsigned.apk` 与 `ImageObfuscator-0.0.<n>-unsigned.ipa`
  自动挂到 GitHub Release `v0.0.<n>`；
- APK 为 debug 签名（可直接安装，正式签名待定），IPA 未签名（需自签后安装）；
- 同分支新运行自动取消旧运行（concurrency）。

## 项目结构

```
lib/
  main.dart                 入口
  theme/app_theme.dart      设计令牌与深浅主题
  pages/home_page.dart      主页面（选图 / 算法 / 密钥 / 批量处理 / 结果）
  services/
    image_codec.dart        编解码（任意格式 -> RGBA -> PNG）
    processor.dart          后台 isolate 处理管线
  obfuscation/              纯 Dart 算法层（与 UI/编解码解耦，可单测复用）
    algorithms.dart         算法枚举、密钥类型、参数校验
    obfuscator.dart         六种算法实现（解密为加密的严格逆运算）
    pixel_image.dart        RGBA 像素缓冲
ios/Runner/
  Obfuscation.swift         Swift 算法移植（App Intents 后台处理用）
  ObfuscateIntents.swift    「混淆图片/解密图片」App Intents + App Shortcuts
scripts/generate_ios_icons.swift  生成 iOS 图标 PNG（仓库不存二进制，CI 构建前运行）
test/obfuscation_test.dart  算法单测与 golden 向量
test/golden_vectors.json    Dart/Swift 共享 golden 向量（防两边算法漂移）
```

## 致谢与许可

算法格式参照开源库 [2195517546/ObfuscationUtils](https://github.com/2195517546/ObfuscationUtils)
（MIT License，Copyright (c) 2025 uiloalxise），本项目算法为独立 Dart 重写，
许可与致谢见 [NOTICE.md](NOTICE.md)。本项目以 MIT 许可发布，见 [LICENSE](LICENSE)。
