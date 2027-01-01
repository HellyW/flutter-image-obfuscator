# NOTICE

本项目的图片混淆算法格式（小番茄 / PicEncrypt 行列 / PicEncrypt 行 / 行像素 /
逐像素 / 方块）参照了开源库 ObfuscationUtils 的公开实现与格式约定，
以保证同算法、同密钥下与该生态工具逐像素兼容。算法代码为本项目独立用 Dart 重写。

- 上游项目：ObfuscationUtils
- 上游仓库：https://github.com/2195517546/ObfuscationUtils
- 上游许可：MIT License，Copyright (c) 2025 uiloalxise

MIT License 全文如下：

```
MIT License

Copyright (c) 2025 uiloalxise

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

兼容性说明（与上游的已知差异，均不影响同参数互还原的常规用法）：

- 小番茄：本项目以「次数 n」表达叠加，位移为 `n × round(0.6180339887 × 像素数) mod 像素数`，
  等价于连续做 n 次；上游以浮点倍率 key 表达（默认 1），n = 1 时两者逐像素一致，
  n > 1 时上游因先乘后取整与连续多次的取整位置不同，结果略有差异。
- PicEncrypt：密钥需显式填写（默认 0.666）；上游工具函数在密钥解析失败时有内部兜底值，
  本项目改为直接校验报错，避免用错密钥还不自知。
- 字符串密钥按 UTF-8 编码参与 MD5（与 Android / 现代桌面 JVM 默认字符集一致）。

界面液态玻璃材质由开源包 real_liquid_glass 提供（iOS 26+ 宿主系统
UIGlassEffect，其他平台为 Flutter 毛玻璃回退）：

- 上游项目：real_liquid_glass 0.3.0
- 上游仓库：https://github.com/kiddo4/real_liquid_glass
- 上游许可：MIT License，Copyright (c) 2026 Taiwo Olanrewaju

网页解码链接的二维码由开源包 qr（纯 Dart 实现，本地生成）编码：

- 上游项目：qr 4.0.1
- 上游仓库：https://github.com/kevmoo/qr.dart
- 上游许可：BSD 3-Clause License，Copyright (c) 2014, the Dart QR project authors
