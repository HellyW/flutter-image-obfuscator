/*
 * 混淆图网页解码器 — 算法库（纯 JS，零依赖，零网络请求）
 *
 * 本文件是 Dart 版 lib/obfuscation/ + lib/services/recognizer.dart 的
 * 逐项移植：六种通用格式（小番茄 / PicEncrypt 行列 / PicEncrypt 行 /
 * 行像素 / 逐像素 / 方块）+ 抗转发（边框参数提取 / QIM / 几何对齐 /
 * 近似还原）+ 自动识别（候选试解自然度打分）+ LSB 隐写提取 +
 * 幻影坦克显影。参数口令（IMGOBF1:）编解码与 App 一致。
 *
 * 对拍：web/test.mjs 用 test/golden_vectors.json 在 Node 里断言逐像素
 * 一致，并用 Dart 生成的抗转发样例（含 JPEG 压缩样例）验证还原。
 *
 * 移植时注意的 Dart 语义（已逐处对齐）：
 * - Dart 的 % 是欧几里得取模（结果非负），JS 的 % 保留符号 → mod()
 * - Dart double.round() 是半值远离零，JS Math.round 是半值向 +∞
 *   → dartRound()
 * - 32 位整数乘法（splitmix PRNG）→ Math.imul + >>> 0
 *
 * 图像表示与 Dart PixelImage 一致：{ rgba: Uint8ClampedArray|Uint8Array,
 * width, height }，RGBA8888 行优先。
 */
(function (global) {
  'use strict';

  // ------------------------------------------------------------ 基础工具

  function mod(a, b) {
    return ((a % b) + b) % b;
  }

  function dartRound(x) {
    return x < 0 ? -Math.floor(-x + 0.5) : Math.floor(x + 0.5);
  }

  function clamp(v, lo, hi) {
    return v < lo ? lo : v > hi ? hi : v;
  }

  function makeImage(rgba, width, height) {
    if (width <= 0 || height <= 0) {
      throw new Error('width/height must be positive: ' + width + 'x' + height);
    }
    if (rgba.length !== width * height * 4) {
      throw new Error(
        'rgba length ' + rgba.length + ' does not match ' + width + 'x' +
          height + ' RGBA (' + width * height * 4 + ' bytes expected)'
      );
    }
    return { rgba: rgba, width: width, height: height };
  }

  function copyImage(img) {
    return makeImage(new Uint8ClampedArray(img.rgba), img.width, img.height);
  }

  function copyPixel(out, outIndex, src, srcIndex) {
    var o = outIndex * 4;
    var s = srcIndex * 4;
    out[o] = src[s];
    out[o + 1] = src[s + 1];
    out[o + 2] = src[s + 2];
    out[o + 3] = src[s + 3];
  }

  // pixel_ops.dart: resizeBilinear
  function resizeBilinear(src, width, height) {
    if (width === src.width && height === src.height) return copyImage(src);
    var out = new Uint8ClampedArray(width * height * 4);
    var scaleX = src.width / width;
    var scaleY = src.height / height;
    for (var y = 0; y < height; y++) {
      var srcY = clamp((y + 0.5) * scaleY - 0.5, 0, src.height - 1);
      var y0 = Math.floor(srcY);
      var y1 = clamp(y0 + 1, 0, src.height - 1);
      var fy = srcY - y0;
      for (var x = 0; x < width; x++) {
        var srcX = clamp((x + 0.5) * scaleX - 0.5, 0, src.width - 1);
        var x0 = Math.floor(srcX);
        var x1 = clamp(x0 + 1, 0, src.width - 1);
        var fx = srcX - x0;
        var d = (y * width + x) * 4;
        for (var c = 0; c < 4; c++) {
          var top =
            src.rgba[(y0 * src.width + x0) * 4 + c] * (1 - fx) +
            src.rgba[(y0 * src.width + x1) * 4 + c] * fx;
          var bottom =
            src.rgba[(y1 * src.width + x0) * 4 + c] * (1 - fx) +
            src.rgba[(y1 * src.width + x1) * 4 + c] * fx;
          out[d + c] = clamp(dartRound(top * (1 - fy) + bottom * fy), 0, 255);
        }
      }
    }
    return makeImage(out, width, height);
  }

  // pixel_ops.dart: cropPixels
  function cropPixels(src, left, top, width, height) {
    var out = new Uint8ClampedArray(width * height * 4);
    for (var y = 0; y < height; y++) {
      var srcOffset = ((top + y) * src.width + left) * 4;
      out.set(src.rgba.subarray(srcOffset, srcOffset + width * 4), y * width * 4);
    }
    return makeImage(out, width, height);
  }

  // pixel_ops.dart: flattenOnWhite
  function flattenOnWhite(src) {
    var opaque = true;
    for (var i = 3; i < src.rgba.length; i += 4) {
      if (src.rgba[i] !== 255) {
        opaque = false;
        break;
      }
    }
    if (opaque) return src;
    var out = new Uint8ClampedArray(src.rgba.length);
    for (var j = 0; j < src.rgba.length; j += 4) {
      var a = src.rgba[j + 3];
      if (a === 255) {
        out[j] = src.rgba[j];
        out[j + 1] = src.rgba[j + 1];
        out[j + 2] = src.rgba[j + 2];
      } else {
        var inv = 255 - a;
        out[j] = Math.floor((src.rgba[j] * a + 255 * inv) / 255);
        out[j + 1] = Math.floor((src.rgba[j + 1] * a + 255 * inv) / 255);
        out[j + 2] = Math.floor((src.rgba[j + 2] * a + 255 * inv) / 255);
      }
      out[j + 3] = 255;
    }
    return makeImage(out, src.width, src.height);
  }

  // ------------------------------------------------------------ MD5（纯 JS）

  var MD5_S = [
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
  ];
  var MD5_K = [];
  for (var ki = 0; ki < 64; ki++) {
    MD5_K.push(Math.floor(Math.abs(Math.sin(ki + 1)) * 4294967296));
  }

  function md5Bytes(input) {
    var origLen = input.length;
    var paddedLen = (((origLen + 8) >> 6) + 1) << 6;
    var msg = new Uint8Array(paddedLen);
    msg.set(input);
    msg[origLen] = 0x80;
    var bitLenLo = (origLen << 3) >>> 0;
    var bitLenHi = Math.floor(origLen / 536870912) >>> 0;
    var p = paddedLen - 8;
    msg[p] = bitLenLo & 0xff;
    msg[p + 1] = (bitLenLo >>> 8) & 0xff;
    msg[p + 2] = (bitLenLo >>> 16) & 0xff;
    msg[p + 3] = (bitLenLo >>> 24) & 0xff;
    msg[p + 4] = bitLenHi & 0xff;
    msg[p + 5] = (bitLenHi >>> 8) & 0xff;
    msg[p + 6] = (bitLenHi >>> 16) & 0xff;
    msg[p + 7] = (bitLenHi >>> 24) & 0xff;

    var a0 = 0x67452301;
    var b0 = 0xefcdab89;
    var c0 = 0x98badcfe;
    var d0 = 0x10325476;
    var m = new Int32Array(16);
    for (var chunk = 0; chunk < paddedLen; chunk += 64) {
      for (var w = 0; w < 16; w++) {
        var o = chunk + w * 4;
        m[w] = msg[o] | (msg[o + 1] << 8) | (msg[o + 2] << 16) | (msg[o + 3] << 24);
      }
      var a = a0;
      var b = b0;
      var c = c0;
      var d = d0;
      for (var i = 0; i < 64; i++) {
        var f;
        var g;
        if (i < 16) {
          f = (b & c) | (~b & d);
          g = i;
        } else if (i < 32) {
          f = (d & b) | (~d & c);
          g = (5 * i + 1) % 16;
        } else if (i < 48) {
          f = b ^ c ^ d;
          g = (3 * i + 5) % 16;
        } else {
          f = c ^ (b | ~d);
          g = (7 * i) % 16;
        }
        var sum = (a + f + MD5_K[i] + m[g]) | 0;
        var s = MD5_S[i];
        var rotated = (sum << s) | (sum >>> (32 - s));
        a = d;
        d = c;
        c = b;
        b = (b + rotated) | 0;
      }
      a0 = (a0 + a) | 0;
      b0 = (b0 + b) | 0;
      c0 = (c0 + c) | 0;
      d0 = (d0 + d) | 0;
    }
    var out = new Uint8Array(16);
    var words = [a0, b0, c0, d0];
    for (var wi = 0; wi < 4; wi++) {
      out[wi * 4] = words[wi] & 0xff;
      out[wi * 4 + 1] = (words[wi] >>> 8) & 0xff;
      out[wi * 4 + 2] = (words[wi] >>> 16) & 0xff;
      out[wi * 4 + 3] = (words[wi] >>> 24) & 0xff;
    }
    return out;
  }

  function utf8Encode(str) {
    if (typeof TextEncoder !== 'undefined') return new TextEncoder().encode(str);
    var utf8 = unescape(encodeURIComponent(str));
    var bytes = new Uint8Array(utf8.length);
    for (var i = 0; i < utf8.length; i++) bytes[i] = utf8.charCodeAt(i);
    return bytes;
  }

  function utf8Decode(bytes) {
    if (typeof TextDecoder !== 'undefined') return new TextDecoder().decode(bytes);
    var s = '';
    for (var i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
    return decodeURIComponent(escape(s));
  }

  function md5Hex(str) {
    var digest = md5Bytes(utf8Encode(str));
    var hex = '';
    for (var i = 0; i < digest.length; i++) {
      hex += (digest[i] < 16 ? '0' : '') + digest[i].toString(16);
    }
    return hex;
  }

  // -------------------------------------------------- 共享置换生成器

  // obfuscator.dart: md5Shuffle
  function md5Shuffle(length, key) {
    var arr = [];
    for (var i = 0; i < length; i++) arr.push(i);
    for (var j = length - 1; j > 0; j--) {
      var rand = parseInt(md5Hex(key + j).substring(0, 7), 16) % (j + 1);
      var tmp = arr[rand];
      arr[rand] = arr[j];
      arr[j] = tmp;
    }
    return arr;
  }

  // obfuscator.dart: logisticPositions
  function logisticPositions(x1, n) {
    var values = new Float64Array(n);
    var x = x1;
    if (n > 0) {
      values[0] = x;
      for (var i = 1; i < n; i++) {
        x = 3.9999999 * x * (1 - x);
        values[i] = x;
      }
    }
    var positions = [];
    for (var j = 0; j < n; j++) positions.push(j);
    positions.sort(function (a, b) {
      if (values[a] !== values[b]) return values[a] < values[b] ? -1 : 1;
      return a - b;
    });
    return { positions: positions, lastValue: n === 0 ? x1 : values[n - 1] };
  }

  // -------------------------------------------------- 小番茄

  function gilbertPositions(width, height) {
    var positions = new Int32Array(width * height);
    var pos = 0;
    function signum(a) {
      return a > 0 ? 1 : a < 0 ? -1 : 0;
    }
    function generate(x, y, ax, ay, bx, by) {
      var w = Math.abs(ax + ay);
      var h = Math.abs(bx + by);
      var dax = signum(ax);
      var day = signum(ay);
      var dbx = signum(bx);
      var dby = signum(by);
      if (h === 1) {
        var cx = x;
        var cy = y;
        for (var i = 0; i < w; i++) {
          positions[pos++] = cx + cy * width;
          cx += dax;
          cy += day;
        }
        return;
      }
      if (w === 1) {
        var cx2 = x;
        var cy2 = y;
        for (var j = 0; j < h; j++) {
          positions[pos++] = cx2 + cy2 * width;
          cx2 += dbx;
          cy2 += dby;
        }
        return;
      }
      var ax2 = Math.floor(ax / 2);
      var ay2 = Math.floor(ay / 2);
      var bx2 = Math.floor(bx / 2);
      var by2 = Math.floor(by / 2);
      var w2 = Math.abs(ax2 + ay2);
      var h2 = Math.abs(bx2 + by2);
      if (2 * w > 3 * h) {
        if ((w2 & 1) === 1 && w > 2) {
          ax2 += dax;
          ay2 += day;
        }
        generate(x, y, ax2, ay2, bx, by);
        generate(x + ax2, y + ay2, ax - ax2, ay - ay2, bx, by);
      } else {
        if ((h2 & 1) === 1 && h > 2) {
          bx2 += dbx;
          by2 += dby;
        }
        generate(x, y, bx2, by2, ax2, ay2);
        generate(x + bx2, y + by2, ax, ay, bx - bx2, by - by2);
        generate(
          x + (ax - dax) + (bx2 - dbx),
          y + (ay - day) + (by2 - dby),
          -bx2,
          -by2,
          -(ax - ax2),
          -(ay - ay2)
        );
      }
    }
    if (width >= height) {
      generate(0, 0, width, 0, 0, height);
    } else {
      generate(0, 0, 0, height, width, 0);
    }
    return positions;
  }

  function tomato(src, encrypt, times) {
    var n = src.width * src.height;
    var positions = gilbertPositions(src.width, src.height);
    var baseOffset = Math.floor(((Math.sqrt(5) - 1) / 2) * n + 0.5) % n;
    var offset = ((times % n) * baseOffset) % n;
    var out = new Uint8ClampedArray(src.rgba.length);
    for (var i = 0; i < n; i++) {
      var shifted = positions[(i + offset) % n];
      if (encrypt) {
        copyPixel(out, shifted, src.rgba, positions[i]);
      } else {
        copyPixel(out, positions[i], src.rgba, shifted);
      }
    }
    return makeImage(out, src.width, src.height);
  }

  // -------------------------------------------------- PicEncrypt 行 / 行列

  function picEncryptRow(src, encrypt, key) {
    var w = src.width;
    var h = src.height;
    var positions = logisticPositions(key, w).positions;
    var out = new Uint8ClampedArray(src.rgba.length);
    for (var i = 0; i < w; i++) {
      var m = positions[i];
      for (var j = 0; j < h; j++) {
        if (encrypt) {
          copyPixel(out, i + j * w, src.rgba, m + j * w);
        } else {
          copyPixel(out, m + j * w, src.rgba, i + j * w);
        }
      }
    }
    return makeImage(out, w, h);
  }

  function picEncryptRowColumn(src, encrypt, key) {
    var w = src.width;
    var h = src.height;
    function rowPass(input, inverse) {
      var out = new Uint8ClampedArray(input.length);
      var x = key;
      for (var j = 0; j < h; j++) {
        var result = logisticPositions(x, w);
        x = result.lastValue;
        var positions = result.positions;
        var offset = j * w;
        for (var i = 0; i < w; i++) {
          if (!inverse) {
            copyPixel(out, i + offset, input, positions[i] + offset);
          } else {
            copyPixel(out, positions[i] + offset, input, i + offset);
          }
        }
      }
      return out;
    }
    function columnPass(input, inverse) {
      var out = new Uint8ClampedArray(input.length);
      var x = key;
      for (var i = 0; i < w; i++) {
        var result = logisticPositions(x, h);
        x = result.lastValue;
        var positions = result.positions;
        for (var j = 0; j < h; j++) {
          if (!inverse) {
            copyPixel(out, i + j * w, input, i + positions[j] * w);
          } else {
            copyPixel(out, i + positions[j] * w, input, i + j * w);
          }
        }
      }
      return out;
    }
    var result = encrypt
      ? columnPass(rowPass(src.rgba, false), false)
      : rowPass(columnPass(src.rgba, true), true);
    return makeImage(result, w, h);
  }

  // -------------------------------------------------- 行像素 / 逐像素 / 方块

  function rowPixel(src, encrypt, key) {
    var w = src.width;
    var h = src.height;
    var xArray = md5Shuffle(w, key);
    var out = new Uint8ClampedArray(src.rgba.length);
    for (var i = 0; i < w; i++) {
      for (var j = 0; j < h; j++) {
        var m = xArray[(xArray[j % w] + i) % w];
        if (encrypt) {
          copyPixel(out, i + j * w, src.rgba, m + j * w);
        } else {
          copyPixel(out, m + j * w, src.rgba, i + j * w);
        }
      }
    }
    return makeImage(out, w, h);
  }

  function perPixel(src, encrypt, key) {
    var w = src.width;
    var h = src.height;
    var xArray = md5Shuffle(w, key);
    var yArray = md5Shuffle(h, key);
    var out = new Uint8ClampedArray(src.rgba.length);
    for (var i = 0; i < w; i++) {
      for (var j = 0; j < h; j++) {
        var m = xArray[(xArray[j % w] + i) % w];
        var n = yArray[(yArray[m % h] + j) % h];
        if (encrypt) {
          copyPixel(out, i + j * w, src.rgba, m + n * w);
        } else {
          copyPixel(out, m + n * w, src.rgba, i + j * w);
        }
      }
    }
    return makeImage(out, w, h);
  }

  function block(src, encrypt, key) {
    var xBlockCount = 32;
    var yBlockCount = 32;
    var w = src.width;
    var h = src.height;
    var xArray = md5Shuffle(xBlockCount, key);
    var yArray = md5Shuffle(yBlockCount, key);
    var newWidth = w % xBlockCount > 0 ? w + xBlockCount - (w % xBlockCount) : w;
    var newHeight =
      h % yBlockCount > 0 ? h + yBlockCount - (h % yBlockCount) : h;
    var blockWidth = Math.floor(newWidth / xBlockCount);
    var blockHeight = Math.floor(newHeight / yBlockCount);
    var out = new Uint8ClampedArray(newWidth * newHeight * 4);
    for (var i = 0; i < newWidth; i++) {
      for (var j = 0; j < newHeight; j++) {
        var n = j;
        var m =
          (xArray[Math.floor(n / blockHeight) % xBlockCount] * blockWidth + i) %
          newWidth;
        m = xArray[Math.floor(m / blockWidth)] * blockWidth + (m % blockWidth);
        n =
          (yArray[Math.floor(m / blockWidth) % yBlockCount] * blockHeight + n) %
          newHeight;
        n = yArray[Math.floor(n / blockHeight)] * blockHeight + (n % blockHeight);
        if (encrypt) {
          copyPixel(out, i + j * newWidth, src.rgba, (m % w) + (n % h) * w);
        } else {
          copyPixel(out, m + n * newWidth, src.rgba, (i % w) + (j % h) * w);
        }
      }
    }
    return makeImage(out, newWidth, newHeight);
  }

  // -------------------------------------------------- 抗转发（robust.dart）

  var ROBUST_QIM_Q = 48;
  var QIM_U = 1;
  var QIM_V = 2;
  var PAYLOAD_BYTES = 20;
  var PAYLOAD_BITS = PAYLOAD_BYTES * 8;

  function robustBlockSize(width, height) {
    var longEdge = Math.max(width, height);
    if (longEdge < 64) return 8;
    if (longEdge <= 768) return 16;
    var rounded = dartRound(longEdge / 64 / 8) * 8;
    return clamp(rounded, 16, 64);
  }

  function robustBorderSize(width, height) {
    return Math.min(width, height) < 192 ? 16 : 24;
  }

  function robustParams(version, blockSize, border, width, height, seed) {
    var paddedWidth = Math.ceil(width / blockSize) * blockSize;
    var paddedHeight = Math.ceil(height / blockSize) * blockSize;
    return {
      version: version,
      blockSize: blockSize,
      border: border,
      width: width,
      height: height,
      seed: seed,
      paddedWidth: paddedWidth,
      paddedHeight: paddedHeight,
      canvasWidth: paddedWidth + border * 2,
      canvasHeight: paddedHeight + border * 2,
    };
  }

  function robustSeedForKey(key) {
    return md5Bytes(utf8Encode('robust:' + key)).subarray(0, 8);
  }

  // splitmix32 PRNG
  function Prng(seed) {
    this.state =
      ((seed[0] | (seed[1] << 8) | (seed[2] << 16) | (seed[3] << 24)) ^
        (seed[4] | (seed[5] << 8) | (seed[6] << 16) | (seed[7] << 24)) ^
        0x9e3779b9) >>>
      0;
  }
  Prng.prototype.next = function () {
    this.state = (this.state + 0x9e3779b9) >>> 0;
    var z = this.state;
    z = Math.imul(z ^ (z >>> 16), 0x21f0aaad) >>> 0;
    z = Math.imul(z ^ (z >>> 15), 0x735a2d97) >>> 0;
    return (z ^ (z >>> 15)) >>> 0;
  };
  Prng.prototype.nextInt = function (bound) {
    return this.next() % bound;
  };

  function tilePlan(tileCount, seed) {
    var prng = new Prng(seed);
    var rotations = [];
    var flips = [];
    var i;
    for (i = 0; i < tileCount; i++) rotations.push(prng.nextInt(4));
    for (i = 0; i < tileCount; i++) flips.push(prng.nextInt(2) === 1);
    var permutation = [];
    for (i = 0; i < tileCount; i++) permutation.push(i);
    for (i = tileCount - 1; i > 0; i--) {
      var j = prng.nextInt(i + 1);
      var tmp = permutation[i];
      permutation[i] = permutation[j];
      permutation[j] = tmp;
    }
    return { permutation: permutation, rotations: rotations, flips: flips };
  }

  function transformPoint(x, y, b, rotation, flip) {
    var px = flip ? b - 1 - x : x;
    var py = y;
    for (var r = 0; r < rotation; r++) {
      var nx = b - 1 - py;
      var ny = px;
      px = nx;
      py = ny;
    }
    return [px, py];
  }

  function inverseTransformPoint(x, y, b, rotation, flip) {
    var px = x;
    var py = y;
    for (var r = 0; r < mod(4 - rotation, 4); r++) {
      var nx = b - 1 - py;
      var ny = px;
      px = nx;
      py = ny;
    }
    if (flip) px = b - 1 - px;
    return [px, py];
  }

  function transformTables(b, inverse) {
    var tables = [];
    for (var rotation = 0; rotation < 4; rotation++) {
      [false, true].forEach(function (flip) {
        var table = new Int32Array(b * b);
        for (var y = 0; y < b; y++) {
          for (var x = 0; x < b; x++) {
            var d = inverse
              ? inverseTransformPoint(x, y, b, rotation, flip)
              : transformPoint(x, y, b, rotation, flip);
            table[y * b + x] = d[1] * b + d[0];
          }
        }
        tables.push(table);
      });
    }
    return tables;
  }

  // 参数头 payload + CRC16
  function crc16(data, length) {
    var crc = 0xffff;
    for (var i = 0; i < length; i++) {
      crc ^= data[i] << 8;
      for (var bit = 0; bit < 8; bit++) {
        crc =
          (crc & 0x8000) !== 0
            ? ((crc << 1) ^ 0x1021) & 0xffff
            : (crc << 1) & 0xffff;
      }
    }
    return crc;
  }

  function encodePayload(params) {
    var out = new Uint8Array(PAYLOAD_BYTES);
    out[0] = 0x52; // 'R'
    out[1] = 0x46; // 'F'
    out[2] = params.version;
    out[3] = params.blockSize;
    out[4] = params.border;
    out[5] = (params.width >> 8) & 0xff;
    out[6] = params.width & 0xff;
    out[7] = (params.height >> 8) & 0xff;
    out[8] = params.height & 0xff;
    out.set(params.seed, 9);
    var check = 0;
    for (var i = 0; i < params.seed.length; i++) check ^= params.seed[i];
    out[17] = check;
    var crc = crc16(out, 18);
    out[18] = (crc >> 8) & 0xff;
    out[19] = crc & 0xff;
    return out;
  }

  function decodePayload(bytes) {
    if (bytes.length !== PAYLOAD_BYTES) return null;
    if (bytes[0] !== 0x52 || bytes[1] !== 0x46) return null;
    if (bytes[2] !== 1) return null;
    var blockSize = bytes[3];
    if ([8, 16, 24, 32, 40, 48, 56, 64].indexOf(blockSize) < 0) return null;
    var border = bytes[4];
    if (border !== 16 && border !== 24) return null;
    var width = (bytes[5] << 8) | bytes[6];
    var height = (bytes[7] << 8) | bytes[8];
    if (width < 8 || height < 8 || width > 20000 || height > 20000) return null;
    var seed = Uint8Array.from(bytes.subarray(9, 17));
    var check = 0;
    for (var i = 0; i < seed.length; i++) check ^= seed[i];
    if (check !== bytes[17]) return null;
    var crc = crc16(bytes, 18);
    if (crc !== ((bytes[18] << 8) | bytes[19])) return null;
    return robustParams(bytes[2], blockSize, border, width, height, seed);
  }

  function payloadBitsOf(payload) {
    var bits = [];
    for (var i = 0; i < payload.length; i++) {
      for (var bit = 7; bit >= 0; bit--) bits.push((payload[i] >> bit) & 1);
    }
    return bits;
  }

  function bitsToPayload(bits) {
    var out = new Uint8Array(PAYLOAD_BYTES);
    for (var i = 0; i < PAYLOAD_BITS; i++) {
      if (bits[i] === 1) out[i >> 3] |= 1 << (7 - (i & 7));
    }
    return out;
  }

  function carrierBit(ordinal) {
    return (ordinal * 37) % PAYLOAD_BITS;
  }

  // 边框几何
  function isMagenta(r, g, b) {
    return r > 140 && b > 140 && g < 120 && r - g > 70 && b - g > 70;
  }

  function robustDetectFrame(image) {
    var w = image.width;
    var h = image.height;
    if (w < 48 || h < 48) return null;
    var rowMagenta = new Float64Array(h);
    var colMagenta = new Float64Array(w);
    for (var y = 0; y < h; y++) {
      var rowCount = 0;
      for (var x = 0; x < w; x++) {
        var o = (y * w + x) * 4;
        if (isMagenta(image.rgba[o], image.rgba[o + 1], image.rgba[o + 2])) {
          rowCount++;
          colMagenta[x]++;
        }
      }
      rowMagenta[y] = rowCount / w;
    }
    for (var cx = 0; cx < w; cx++) colMagenta[cx] /= h;
    var contentRows = [];
    var contentCols = [];
    for (var ry = 0; ry < h; ry++) if (rowMagenta[ry] < 0.5) contentRows.push(ry);
    for (var rx = 0; rx < w; rx++) if (colMagenta[rx] < 0.5) contentCols.push(rx);
    if (contentRows.length === 0 || contentCols.length === 0) return null;
    var top = contentRows[0];
    var bottom = contentRows[contentRows.length - 1];
    var left = contentCols[0];
    var right = contentCols[contentCols.length - 1];
    var frame = {
      left: left,
      top: top,
      width: right - left + 1,
      height: bottom - top + 1,
      thicknessLeft: left,
      thicknessTop: top,
      thicknessRight: w - 1 - right,
      thicknessBottom: h - 1 - bottom,
    };
    frame.minThickness = Math.min(
      frame.thicknessLeft,
      frame.thicknessTop,
      frame.thicknessRight,
      frame.thicknessBottom
    );
    if (frame.minThickness < 2) return null;
    if (frame.width < w * 0.5 || frame.height < h * 0.5) return null;
    function magentaAt(px, py) {
      var o = (py * w + px) * 4;
      return isMagenta(image.rgba[o], image.rgba[o + 1], image.rgba[o + 2]);
    }
    var midX = left + Math.floor(frame.width / 2);
    var midY = top + Math.floor(frame.height / 2);
    var samples = [
      magentaAt(midX, Math.max(0, top - 2)),
      magentaAt(midX, Math.min(h - 1, bottom + 2)),
      magentaAt(Math.max(0, left - 2), midY),
      magentaAt(Math.min(w - 1, right + 2), midY),
    ];
    if (samples.filter(Boolean).length < 3) return null;
    return frame;
  }

  // QIM + 色块载体
  function dctBasis(u) {
    var basis = [];
    for (var x = 0; x < 8; x++) {
      basis.push(Math.sqrt(2 / 8) * Math.cos(((2 * x + 1) * u * Math.PI) / 16));
    }
    return basis;
  }
  var BASIS_U = dctBasis(QIM_U);
  var BASIS_V = dctBasis(QIM_V);

  function perimeterBlocks(canvasW, canvasH, border) {
    var bw = Math.floor(canvasW / 8);
    var bh = Math.floor(canvasH / 8);
    var depth = Math.floor(border / 8);
    var blocks = [];
    for (var by = 0; by < bh; by++) {
      for (var bx = 0; bx < bw; bx++) {
        if (bx < depth || by < depth || bx >= bw - depth || by >= bh - depth) {
          blocks.push([bx, by]);
        }
      }
    }
    return blocks;
  }

  function frameCells(canvasW, canvasH, border) {
    var cells = [];
    var mid = Math.floor(border / 2) - 4;
    var x;
    var y;
    for (x = border; x + 8 <= canvasW - border; x += 8) cells.push([x, mid]);
    for (y = border; y + 8 <= canvasH - border; y += 8) {
      cells.push([canvasW - border + mid, y]);
    }
    for (x = canvasW - border - 8; x >= border; x -= 8) {
      cells.push([x, canvasH - border + mid]);
    }
    for (y = canvasH - border - 8; y >= border; y -= 8) cells.push([mid, y]);
    return cells;
  }

  function embedHeader(canvas, params) {
    var bits = payloadBitsOf(encodePayload(params));
    var w = canvas.width;
    var cells = frameCells(w, canvas.height, params.border);
    var i;
    for (i = 0; i < cells.length; i++) {
      var cx = cells[i][0];
      var cy = cells[i][1];
      var dark = bits[carrierBit(i)] === 1;
      var value = dark ? 150 : 255;
      for (var y = cy; y < cy + 8; y++) {
        for (var x = cx; x < cx + 8; x++) {
          var o = (y * w + x) * 4;
          canvas.rgba[o] = value;
          canvas.rgba[o + 1] = 0;
          canvas.rgba[o + 2] = value;
          canvas.rgba[o + 3] = 255;
        }
      }
    }
    var blocks = perimeterBlocks(w, canvas.height, params.border);
    for (i = 0; i < blocks.length; i++) {
      var bx = blocks[i][0];
      var by = blocks[i][1];
      var bit = bits[carrierBit(i)];
      var coeff = 0;
      var yy;
      var xx;
      for (yy = 0; yy < 8; yy++) {
        for (xx = 0; xx < 8; xx++) {
          var oo = ((by * 8 + yy) * w + bx * 8 + xx) * 4;
          var lum =
            (canvas.rgba[oo] + canvas.rgba[oo + 1] + canvas.rgba[oo + 2]) / 3;
          coeff += lum * BASIS_U[yy] * BASIS_V[xx];
        }
      }
      var target =
        dartRound((coeff - (bit * ROBUST_QIM_Q) / 2) / ROBUST_QIM_Q) *
          ROBUST_QIM_Q +
        (bit * ROBUST_QIM_Q) / 2;
      var delta = target - coeff;
      if (delta === 0) continue;
      for (yy = 0; yy < 8; yy++) {
        for (xx = 0; xx < 8; xx++) {
          var o2 = ((by * 8 + yy) * w + bx * 8 + xx) * 4;
          var d = dartRound(delta * BASIS_U[yy] * BASIS_V[xx]);
          for (var c = 0; c < 3; c++) {
            canvas.rgba[o2 + c] = clamp(canvas.rgba[o2 + c] + d, 0, 255);
          }
        }
      }
    }
  }

  function sampleLuminance(src, transform, x, y) {
    var sx = x * transform.scaleX + transform.offsetX;
    var sy = y * transform.scaleY + transform.offsetY;
    if (sx < -0.5 || sy < -0.5 || sx > src.width - 0.5 || sy > src.height - 0.5) {
      return null;
    }
    var cx = clamp(sx, 0, src.width - 1);
    var cy = clamp(sy, 0, src.height - 1);
    var x0 = Math.floor(cx);
    var y0 = Math.floor(cy);
    var x1 = Math.min(x0 + 1, src.width - 1);
    var y1 = Math.min(y0 + 1, src.height - 1);
    var fx = cx - x0;
    var fy = cy - y0;
    function lum(px, py) {
      var o = (py * src.width + px) * 4;
      return (src.rgba[o] + src.rgba[o + 1] + src.rgba[o + 2]) / 3;
    }
    var top = lum(x0, y0) * (1 - fx) + lum(x1, y0) * fx;
    var bottom = lum(x0, y1) * (1 - fx) + lum(x1, y1) * fx;
    return top * (1 - fy) + bottom * fy;
  }

  function extractWithTransform(src, transform, border) {
    var qimVotes = new Int32Array(PAYLOAD_BITS);
    var blocks = perimeterBlocks(transform.canvasW, transform.canvasH, border);
    var i;
    for (i = 0; i < blocks.length; i++) {
      var bx = blocks[i][0];
      var by = blocks[i][1];
      var coeff = 0;
      var sampled = 0;
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          var lum = sampleLuminance(src, transform, bx * 8 + x + 0.5, by * 8 + y + 0.5);
          if (lum === null) continue;
          coeff += lum * BASIS_U[y] * BASIS_V[x];
          sampled++;
        }
      }
      if (sampled < 48) continue;
      var r = mod(coeff, ROBUST_QIM_Q);
      var bit =
        Math.abs(r - ROBUST_QIM_Q / 2) < Math.min(r, ROBUST_QIM_Q - r) ? 1 : 0;
      qimVotes[carrierBit(i)] += bit === 1 ? 1 : -1;
    }
    var fromQim = decodePayload(
      bitsToPayload(Array.from(qimVotes, function (v) { return v > 0 ? 1 : 0; }))
    );
    if (fromQim !== null && fromQim.border === border) return fromQim;

    var cellVotes = new Int32Array(PAYLOAD_BITS);
    var cells = frameCells(transform.canvasW, transform.canvasH, border);
    for (i = 0; i < cells.length; i++) {
      var cx = cells[i][0];
      var cy = cells[i][1];
      var sum = 0;
      var count = 0;
      var offsets = [2.5, 5.5];
      for (var a = 0; a < 2; a++) {
        for (var b = 0; b < 2; b++) {
          var lum2 = sampleLuminance(src, transform, cx + offsets[b], cy + offsets[a]);
          if (lum2 === null) continue;
          sum += lum2;
          count++;
        }
      }
      if (count === 0) continue;
      var dark = sum / count < 135;
      cellVotes[carrierBit(i)] += dark ? 1 : -1;
    }
    var fromCells = decodePayload(
      bitsToPayload(Array.from(cellVotes, function (v) { return v > 0 ? 1 : 0; }))
    );
    if (fromCells !== null && fromCells.border === border) return fromCells;
    return null;
  }

  function robustExtractParams(image) {
    var frame = robustDetectFrame(image);
    if (frame === null) return null;
    return extractParams(image, frame);
  }

  function extractParams(image, frame) {
    var hypotheses = [];
    var borders = [24, 16];
    borders.forEach(function (border) {
      hypotheses.push([
        {
          canvasW: image.width & ~7,
          canvasH: image.height & ~7,
          scaleX: 1,
          scaleY: 1,
          offsetX: 0,
          offsetY: 0,
        },
        border,
      ]);
    });
    borders.forEach(function (border) {
      hypotheses.push([
        {
          canvasW: frame.width + border * 2,
          canvasH: frame.height + border * 2,
          scaleX: 1,
          scaleY: 1,
          offsetX: frame.left - border,
          offsetY: frame.top - border,
        },
        border,
      ]);
    });
    var scaled = [];
    borders.forEach(function (border) {
      var thicknessScale = frame.minThickness / border;
      for (
        var paddedW = Math.ceil(frame.width / 1.05 / 8) * 8;
        paddedW <= frame.width / 0.18;
        paddedW += 8
      ) {
        var scaleX = frame.width / paddedW;
        var paddedH = dartRound(frame.height / scaleX / 8) * 8;
        if (paddedH < 16) continue;
        var scaleY = frame.height / paddedH;
        if (Math.abs(scaleX - scaleY) / scaleX > 0.03) continue;
        if (frame.minThickness > border * scaleX + 2) continue;
        var closeness = Math.abs(Math.log(scaleX / thicknessScale));
        scaled.push([
          closeness,
          {
            canvasW: paddedW + border * 2,
            canvasH: paddedH + border * 2,
            scaleX: scaleX,
            scaleY: scaleY,
            offsetX: frame.left - border * scaleX,
            offsetY: frame.top - border * scaleY,
          },
          border,
        ]);
      }
    });
    scaled.sort(function (a, b) { return a[0] - b[0]; });
    scaled.slice(0, 160).forEach(function (entry) {
      hypotheses.push([entry[1], entry[2]]);
    });

    for (var i = 0; i < hypotheses.length; i++) {
      var params = extractWithTransform(image, hypotheses[i][0], hypotheses[i][1]);
      if (params === null) continue;
      var scaleX = frame.width / params.paddedWidth;
      var scaleY = frame.height / params.paddedHeight;
      if (scaleX < 0.15 || scaleX > 1.1) continue;
      if (Math.abs(scaleX - scaleY) / scaleX > 0.04) continue;
      return params;
    }
    return null;
  }

  function robustEncrypt(source, key) {
    if (source.width < 192 || source.height < 144) {
      throw new Error(
        '抗转发适合较大的图（至少 192×144），这张图 ' +
          source.width + '×' + source.height + ' 太小，请换其他算法'
      );
    }
    var flat = flattenOnWhite(source);
    var blockSize = robustBlockSize(flat.width, flat.height);
    var border = robustBorderSize(flat.width, flat.height);
    var params = robustParams(
      1,
      blockSize,
      border,
      flat.width,
      flat.height,
      robustSeedForKey(key)
    );
    var gw = params.paddedWidth / blockSize;
    var gh = params.paddedHeight / blockSize;
    var plan = tilePlan(gw * gh, params.seed);
    var canvas = makeImage(
      new Uint8ClampedArray(params.canvasWidth * params.canvasHeight * 4),
      params.canvasWidth,
      params.canvasHeight
    );
    for (var p = 0; p < canvas.width * canvas.height; p++) {
      canvas.rgba[p * 4] = 255;
      canvas.rgba[p * 4 + 1] = 0;
      canvas.rgba[p * 4 + 2] = 255;
      canvas.rgba[p * 4 + 3] = 255;
    }
    var tables = transformTables(blockSize, false);
    for (var tile = 0; tile < gw * gh; tile++) {
      var srcTx = tile % gw;
      var srcTy = Math.floor(tile / gw);
      var dest = plan.permutation[tile];
      var destTx = dest % gw;
      var destTy = Math.floor(dest / gw);
      var table = tables[plan.rotations[tile] * 2 + (plan.flips[tile] ? 1 : 0)];
      var destOriginX = border + destTx * blockSize;
      var destOriginY = border + destTy * blockSize;
      for (var y = 0; y < blockSize; y++) {
        var sy = Math.min(srcTy * blockSize + y, flat.height - 1);
        var srcRow = sy * flat.width;
        for (var x = 0; x < blockSize; x++) {
          var sx = Math.min(srcTx * blockSize + x, flat.width - 1);
          var offset = table[y * blockSize + x];
          var s = (srcRow + sx) * 4;
          var d =
            ((destOriginY + Math.floor(offset / blockSize)) * canvas.width +
              destOriginX +
              (offset % blockSize)) *
            4;
          canvas.rgba[d] = flat.rgba[s];
          canvas.rgba[d + 1] = flat.rgba[s + 1];
          canvas.rgba[d + 2] = flat.rgba[s + 2];
          canvas.rgba[d + 3] = 255;
        }
      }
    }
    embedHeader(canvas, params);
    return canvas;
  }

  function robustDecrypt(source, key) {
    var frame = robustDetectFrame(source);
    if (frame === null) {
      throw new Error(
        '没有找到抗转发定位边框：这张图可能不是抗转发格式，' +
          '或边框已被裁掉/压缩得太厉害，无法对齐还原'
      );
    }
    var params = extractParams(source, frame);
    if (params !== null) return restoreRobust(source, frame, params, true);
    var best = null;
    var bestScore = Infinity;
    var sizes = [16, 24, 32, 48, 64, 8];
    for (var i = 0; i < sizes.length; i++) {
      var guess = robustParams(
        1,
        sizes[i],
        24,
        frame.width,
        frame.height,
        robustSeedForKey(key)
      );
      var restored = restoreRobust(source, frame, guess, false);
      var score = gradientScore(restored);
      if (score < bestScore) {
        bestScore = score;
        best = restored;
      }
    }
    if (best === null || bestScore > 26) {
      throw new Error(
        '参数头提取失败，手动密钥也无法还原（密钥可能不对，' +
          '或图片被压缩/裁剪得太厉害）'
      );
    }
    return best;
  }

  function restoreRobust(source, frame, params, cropToOriginal) {
    var inner = cropPixels(source, frame.left, frame.top, frame.width, frame.height);
    var grid =
      inner.width === params.paddedWidth && inner.height === params.paddedHeight
        ? inner
        : resizeBilinear(inner, params.paddedWidth, params.paddedHeight);
    var b = params.blockSize;
    var gw = params.paddedWidth / b;
    var gh = params.paddedHeight / b;
    var plan = tilePlan(gw * gh, params.seed);
    var out = makeImage(
      new Uint8ClampedArray(params.paddedWidth * params.paddedHeight * 4),
      params.paddedWidth,
      params.paddedHeight
    );
    var tables = transformTables(b, true);
    for (var tile = 0; tile < gw * gh; tile++) {
      var dest = plan.permutation[tile];
      var destTx = dest % gw;
      var destTy = Math.floor(dest / gw);
      var srcTx = tile % gw;
      var srcTy = Math.floor(tile / gw);
      var table = tables[plan.rotations[tile] * 2 + (plan.flips[tile] ? 1 : 0)];
      for (var y = 0; y < b; y++) {
        var srcRow = (destTy * b + y) * grid.width + destTx * b;
        for (var x = 0; x < b; x++) {
          var offset = table[y * b + x];
          var s = (srcRow + x) * 4;
          var d =
            ((srcTy * b + Math.floor(offset / b)) * out.width +
              srcTx * b +
              (offset % b)) *
            4;
          out.rgba[d] = grid.rgba[s];
          out.rgba[d + 1] = grid.rgba[s + 1];
          out.rgba[d + 2] = grid.rgba[s + 2];
          out.rgba[d + 3] = 255;
        }
      }
    }
    if (
      !cropToOriginal ||
      (params.width === params.paddedWidth && params.height === params.paddedHeight)
    ) {
      return out;
    }
    return cropPixels(out, 0, 0, params.width, params.height);
  }

  function gradientScore(image) {
    var sum = 0;
    var count = 0;
    var stepX = Math.max(1, Math.floor(image.width / 128));
    var stepY = Math.max(1, Math.floor(image.height / 128));
    function diff(a, b) {
      var d =
        (Math.abs(image.rgba[a] - image.rgba[b]) +
          Math.abs(image.rgba[a + 1] - image.rgba[b + 1]) +
          Math.abs(image.rgba[a + 2] - image.rgba[b + 2])) /
        3;
      return d > 64 ? 64 : d;
    }
    var y;
    var x;
    for (y = 0; y < image.height; y += stepY) {
      for (x = 0; x < image.width - 1; x += stepX) {
        sum += diff((y * image.width + x) * 4, (y * image.width + x + 1) * 4);
        count++;
      }
    }
    for (y = 0; y < image.height - 1; y += stepY) {
      for (x = 0; x < image.width; x += stepX) {
        sum += diff((y * image.width + x) * 4, ((y + 1) * image.width + x) * 4);
        count++;
      }
    }
    return count === 0 ? 0 : sum / count;
  }

  // -------------------------------------------------- 隐写 / 幻影坦克（stego.dart）

  var LSB_HEADER_BYTES = 14;
  var LSB_FLAG_TOMATO = 1;

  function lsbCapacityBytes(width, height) {
    return Math.floor((width * height * 3) / 8) - LSB_HEADER_BYTES;
  }

  function crc32(data) {
    var crc = 0xffffffff;
    for (var i = 0; i < data.length; i++) {
      crc ^= data[i];
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc & 1) !== 0 ? (crc >>> 1) ^ 0xedb88320 : crc >>> 1;
      }
    }
    return (crc ^ 0xffffffff) >>> 0;
  }

  function lsbEmbed(cover, payload, flags) {
    flags = flags || 0;
    var capacity = lsbCapacityBytes(cover.width, cover.height);
    if (payload.length > capacity) {
      throw new Error(
        '封面容量不足：这张封面最多能藏 ' + capacity +
          ' 字节，要藏的内容有 ' + payload.length + ' 字节，请换更大的封面图'
      );
    }
    var stream = new Uint8Array(LSB_HEADER_BYTES + payload.length);
    stream.set([0x49, 0x4d, 0x47, 0x4f], 0); // 'IMGO'
    stream[4] = 1;
    stream[5] = flags & 0xff;
    var length = payload.length;
    stream[6] = (length >>> 24) & 0xff;
    stream[7] = (length >>> 16) & 0xff;
    stream[8] = (length >>> 8) & 0xff;
    stream[9] = length & 0xff;
    var crc = crc32(payload);
    stream[10] = (crc >>> 24) & 0xff;
    stream[11] = (crc >>> 16) & 0xff;
    stream[12] = (crc >>> 8) & 0xff;
    stream[13] = crc & 0xff;
    stream.set(payload, LSB_HEADER_BYTES);

    var out = copyImage(cover);
    var bitIndex = 0;
    var totalBits = stream.length * 8;
    var pixelCount = cover.width * cover.height;
    for (var pixel = 0; pixel < pixelCount && bitIndex < totalBits; pixel++) {
      for (var channel = 0; channel < 3 && bitIndex < totalBits; channel++) {
        var bit = (stream[bitIndex >> 3] >> (7 - (bitIndex & 7))) & 1;
        var o = pixel * 4 + channel;
        out.rgba[o] = (out.rgba[o] & 0xfe) | bit;
        bitIndex++;
      }
    }
    return out;
  }

  function lsbExtract(image) {
    var totalBytes = Math.floor((image.width * image.height * 3) / 8);
    if (totalBytes < LSB_HEADER_BYTES) {
      throw new Error('这张图太小，不可能藏有内容');
    }
    function readBytes(count) {
      var out = new Uint8Array(count);
      var bitIndex = 0;
      var totalBits = count * 8;
      var pixelCount = image.width * image.height;
      for (var pixel = 0; pixel < pixelCount && bitIndex < totalBits; pixel++) {
        for (var channel = 0; channel < 3 && bitIndex < totalBits; channel++) {
          var bit = image.rgba[pixel * 4 + channel] & 1;
          if (bit === 1) out[bitIndex >> 3] |= 1 << (7 - (bitIndex & 7));
          bitIndex++;
        }
      }
      return out;
    }
    var header = readBytes(LSB_HEADER_BYTES);
    if (
      header[0] !== 0x49 || header[1] !== 0x4d || header[2] !== 0x47 ||
      header[3] !== 0x4f || header[4] !== 1
    ) {
      throw new Error(
        '没有检测到隐藏内容：这张图不是隐写封面图，' +
          '或隐藏内容已被压缩/转码破坏（隐写图必须以 PNG 原图直传）'
      );
    }
    var length =
      ((header[6] << 24) | (header[7] << 16) | (header[8] << 8) | header[9]) >>> 0;
    if (length > totalBytes - LSB_HEADER_BYTES) {
      throw new Error('隐藏内容已损坏（长度校验失败），可能被压缩过');
    }
    var stream = readBytes(LSB_HEADER_BYTES + length);
    var payload = stream.subarray(LSB_HEADER_BYTES);
    var expectedCrc =
      ((header[10] << 24) | (header[11] << 16) | (header[12] << 8) | header[13]) >>>
      0;
    if (crc32(payload) !== expectedCrc) {
      throw new Error('隐藏内容已损坏（校验和不一致），可能被压缩过');
    }
    return { payload: Uint8Array.from(payload), flags: header[5] };
  }

  function phantomTank(onWhite, onBlack) {
    var white = flattenOnWhite(onWhite);
    var black =
      onBlack.width === white.width && onBlack.height === white.height
        ? flattenOnWhite(onBlack)
        : flattenOnWhite(resizeBilinear(onBlack, white.width, white.height));
    var out = new Uint8ClampedArray(white.rgba.length);
    function gray1000(image, o) {
      return image.rgba[o] * 299 + image.rgba[o + 1] * 587 + image.rgba[o + 2] * 114;
    }
    for (var o = 0; o < white.rgba.length; o += 4) {
      var a = 0.5 + gray1000(white, o) / 510000;
      var b = gray1000(black, o) / 510000;
      var alpha = clamp(1 - (a - b), 0.02, 1.0);
      var rgb = clamp(b / alpha, 0.0, 1.0);
      var value = dartRound(rgb * 255);
      out[o] = value;
      out[o + 1] = value;
      out[o + 2] = value;
      out[o + 3] = clamp(dartRound(alpha * 255), 1, 255);
    }
    return makeImage(out, white.width, white.height);
  }

  function compositeOver(image, background) {
    var out = new Uint8ClampedArray(image.rgba.length);
    for (var o = 0; o < image.rgba.length; o += 4) {
      var alpha = image.rgba[o + 3] / 255;
      for (var c = 0; c < 3; c++) {
        out[o + c] = clamp(
          dartRound(image.rgba[o + c] * alpha + background * (1 - alpha)),
          0,
          255
        );
      }
      out[o + 3] = 255;
    }
    return makeImage(out, image.width, image.height);
  }

  function psnr(a, b) {
    var sum = 0;
    var count = Math.min(a.width * a.height, b.width * b.height);
    for (var pixel = 0; pixel < count; pixel++) {
      for (var c = 0; c < 3; c++) {
        var d = a.rgba[pixel * 4 + c] - b.rgba[pixel * 4 + c];
        sum += d * d;
      }
    }
    if (sum === 0) return 99;
    var mse = sum / (count * 3);
    return (10 * Math.log((255 * 255) / mse)) / Math.LN10;
  }

  // -------------------------------------------------- 统一入口（obfuscator.dart）

  var ALGORITHMS = {
    robust: { name: '抗转发', keyKind: 'string' },
    tomato: { name: '小番茄', keyKind: 'none' },
    picEncryptRowColumn: { name: 'PicEncrypt 行列', keyKind: 'logisticDecimal' },
    picEncryptRow: { name: 'PicEncrypt 行', keyKind: 'logisticDecimal' },
    rowPixel: { name: '行像素', keyKind: 'string' },
    perPixel: { name: '逐像素', keyKind: 'string' },
    block: { name: '方块', keyKind: 'string' },
  };

  function normalizeOptions(options) {
    options = options || {};
    return {
      tomatoTimes: options.tomatoTimes == null ? 1 : options.tomatoTimes,
      logisticKey: options.logisticKey == null ? 0.666 : options.logisticKey,
      stringKey: options.stringKey == null ? '0.666' : options.stringKey,
    };
  }

  function validateOptions(algorithm, options) {
    var info = ALGORITHMS[algorithm];
    if (!info) throw new Error('未知算法：' + algorithm);
    if (info.keyKind === 'none' && options.tomatoTimes < 1) {
      throw new Error('次数必须至少为 1');
    }
    if (
      info.keyKind === 'logisticDecimal' &&
      (!isFinite(options.logisticKey) ||
        options.logisticKey <= 0 ||
        options.logisticKey >= 1)
    ) {
      throw new Error('密钥必须是 0 和 1 之间的小数（不含 0 和 1）');
    }
  }

  function processPixels(source, algorithm, mode, options) {
    options = normalizeOptions(options);
    validateOptions(algorithm, options);
    var encrypt = mode === 'encrypt';
    switch (algorithm) {
      case 'robust':
        return encrypt
          ? robustEncrypt(source, options.stringKey)
          : robustDecrypt(source, options.stringKey);
      case 'tomato':
        return tomato(source, encrypt, options.tomatoTimes);
      case 'picEncryptRowColumn':
        return picEncryptRowColumn(source, encrypt, options.logisticKey);
      case 'picEncryptRow':
        return picEncryptRow(source, encrypt, options.logisticKey);
      case 'rowPixel':
        return rowPixel(source, encrypt, options.stringKey);
      case 'perPixel':
        return perPixel(source, encrypt, options.stringKey);
      case 'block':
        return block(source, encrypt, options.stringKey);
      default:
        throw new Error('未知算法：' + algorithm);
    }
  }

  // -------------------------------------------------- 参数口令（param_preset.dart）

  var PARAM_TOKEN_PREFIX = 'IMGOBF1:';

  function base64UrlEncode(bytes) {
    var binary = '';
    for (var i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
    var b64;
    if (typeof btoa !== 'undefined') {
      b64 = btoa(binary);
    } else {
      b64 = Buffer.from(bytes).toString('base64');
    }
    return b64.replace(/\+/g, '-').replace(/\//g, '_');
  }

  function base64UrlDecode(text) {
    var b64 = text.replace(/-/g, '+').replace(/_/g, '/');
    while (b64.length % 4 !== 0) b64 += '=';
    if (typeof atob !== 'undefined') {
      var binary = atob(b64);
      var bytes = new Uint8Array(binary.length);
      for (var i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
      return bytes;
    }
    return new Uint8Array(Buffer.from(b64, 'base64'));
  }

  function encodeParamToken(params) {
    var payload = JSON.stringify({
      m: params.mode,
      a: params.algorithm,
      t: params.tomatoTimes,
      l: params.logisticKey,
      s: params.stringKey,
    });
    return PARAM_TOKEN_PREFIX + base64UrlEncode(utf8Encode(payload));
  }

  // 从任意文本（含整段聊天记录、网页链接 ?p= 参数）里提取口令参数。
  // 链接里的 p 是口令去掉 IMGOBF1: 前缀后的 base64url 载荷。
  function decodeParamToken(text) {
    if (!text) return null;
    var match = /IMGOBF1:([A-Za-z0-9_\-=]+)/.exec(text);
    var encoded = null;
    if (match) {
      encoded = match[1];
    } else {
      var linkMatch = /[?&#]p=([A-Za-z0-9_\-=%]+)/.exec(text);
      if (linkMatch) {
        try {
          encoded = decodeURIComponent(linkMatch[1]);
        } catch (e) {
          encoded = linkMatch[1];
        }
        var inner = /IMGOBF1:([A-Za-z0-9_\-=]+)/.exec(encoded);
        if (inner) encoded = inner[1];
      } else if (/^[A-Za-z0-9_\-=]+$/.test(text.trim())) {
        encoded = text.trim();
      }
    }
    if (!encoded) return null;
    try {
      var decoded = JSON.parse(utf8Decode(base64UrlDecode(encoded)));
      if (!decoded || typeof decoded !== 'object') return null;
      if (!ALGORITHMS[decoded.a]) return null;
      if (decoded.m !== 'encrypt' && decoded.m !== 'decrypt') return null;
      var params = {
        mode: decoded.m,
        algorithm: decoded.a,
        tomatoTimes: decoded.t == null ? 1 : Math.trunc(decoded.t),
        logisticKey: decoded.l == null ? 0.666 : Number(decoded.l),
        stringKey: decoded.s == null ? '0.666' : String(decoded.s),
      };
      validateOptions(params.algorithm, params);
      return params;
    } catch (e) {
      return null;
    }
  }

  // -------------------------------------------------- 自动识别（recognizer.dart）

  function candidateLabel(candidate) {
    var info = ALGORITHMS[candidate.algorithm];
    var param;
    if (candidate.paramLabelOverride) {
      param = candidate.paramLabelOverride;
    } else if (info.keyKind === 'none') {
      param = '次数 ×' + candidate.options.tomatoTimes;
    } else if (info.keyKind === 'logisticDecimal') {
      param = '密钥 ' + candidate.options.logisticKey;
    } else {
      param =
        candidate.options.stringKey === ''
          ? '空密钥'
          : '密钥 ' + candidate.options.stringKey;
    }
    return info.name + ' · ' + param;
  }

  function dedupeKey(candidate) {
    var info = ALGORITHMS[candidate.algorithm];
    if (info.keyKind === 'none') {
      return candidate.algorithm + '|' + candidate.options.tomatoTimes;
    }
    if (info.keyKind === 'logisticDecimal') {
      return candidate.algorithm + '|' + candidate.options.logisticKey;
    }
    return candidate.algorithm + '|' + candidate.options.stringKey;
  }

  function recognitionCandidates(extra) {
    extra = extra || [];
    var seen = {};
    var result = [];
    function add(c) {
      c.options = normalizeOptions(c.options);
      var key = dedupeKey(c);
      if (!seen[key]) {
        seen[key] = true;
        result.push(c);
      }
    }
    extra.slice(0, 8).forEach(function (c) {
      add({ algorithm: c.algorithm, options: c.options, fromUser: true });
    });
    [1, 2, 3].forEach(function (times) {
      add({ algorithm: 'tomato', options: { tomatoTimes: times } });
    });
    ['picEncryptRowColumn', 'picEncryptRow'].forEach(function (algorithm) {
      [0.666, 0.114514, 0.1145, 0.5].forEach(function (key) {
        add({ algorithm: algorithm, options: { logisticKey: key } });
      });
    });
    ['robust', 'rowPixel', 'perPixel', 'block'].forEach(function (algorithm) {
      ['0.666', '0.114514', ''].forEach(function (key) {
        add({ algorithm: algorithm, options: { stringKey: key } });
      });
    });
    return result;
  }

  function pixelDifference(rgba, indexA, indexB) {
    var a = indexA * 4;
    var b = indexB * 4;
    var diff =
      (Math.abs(rgba[a] - rgba[b]) +
        Math.abs(rgba[a + 1] - rgba[b + 1]) +
        Math.abs(rgba[a + 2] - rgba[b + 2])) /
      3;
    return diff > 64 ? 64 : diff;
  }

  function SampleGrid(width, height, dense) {
    this.generalH = [];
    this.generalV = [];
    this.boundaryH = [];
    this.boundaryV = [];
    var target = dense ? 96 : 32;
    var stepX = Math.max(1, Math.floor(width / target));
    var stepY = Math.max(1, Math.floor(height / target));
    var x;
    var y;
    for (y = Math.floor(stepY / 2); y < height - 1; y += stepY) {
      for (x = Math.floor(stepX / 2); x < width - 1; x += stepX) {
        this.generalH.push([x, y]);
        this.generalV.push([x, y]);
      }
    }
    if (width >= 64 && height >= 64) {
      var boundaryTarget = dense ? 64 : 24;
      var bStepY = Math.max(1, Math.floor(height / boundaryTarget));
      var bStepX = Math.max(1, Math.floor(width / boundaryTarget));
      for (var k = 1; k < 32; k++) {
        var bx = Math.floor((k * width) / 32);
        if (bx > 0 && bx < width) {
          for (y = Math.floor(bStepY / 2); y < height; y += bStepY) {
            this.boundaryH.push([bx - 1, y]);
          }
        }
        var by = Math.floor((k * height) / 32);
        if (by > 0 && by < height) {
          for (x = Math.floor(bStepX / 2); x < width; x += bStepX) {
            this.boundaryV.push([x, by - 1]);
          }
        }
      }
    }
    if (this.generalH.length === 0) {
      for (y = 0; y < height - 1; y++) {
        for (x = 0; x < width - 1; x++) {
          this.generalH.push([x, y]);
          this.generalV.push([x, y]);
        }
      }
    }
  }
  SampleGrid.prototype.neededPositions = function () {
    var needed = new Set();
    function addPair(pairs, dx, dy) {
      pairs.forEach(function (pair) {
        needed.add(pair[1] * 100000 + pair[0]);
        needed.add((pair[1] + dy) * 100000 + pair[0] + dx);
      });
    }
    addPair(this.generalH, 1, 0);
    addPair(this.generalV, 0, 1);
    addPair(this.boundaryH, 1, 0);
    addPair(this.boundaryV, 0, 1);
    return needed;
  };

  function meanPairDiff(source, pairs, dx, dy, sourceIndexAt) {
    if (pairs.length === 0) return 0;
    var sum = 0;
    var count = 0;
    for (var i = 0; i < pairs.length; i++) {
      var a = sourceIndexAt(pairs[i][0], pairs[i][1]);
      var b = sourceIndexAt(pairs[i][0] + dx, pairs[i][1] + dy);
      if (source.rgba[a * 4 + 3] < 10 && source.rgba[b * 4 + 3] < 10) continue;
      sum += pixelDifference(source.rgba, a, b);
      count++;
    }
    return count === 0 ? 0 : sum / count;
  }

  function scorePairs(source, grid, sourceIndexAt) {
    var general = Math.max(
      meanPairDiff(source, grid.generalH, 1, 0, sourceIndexAt),
      meanPairDiff(source, grid.generalV, 0, 1, sourceIndexAt)
    );
    var boundary = Math.max(
      meanPairDiff(source, grid.boundaryH, 1, 0, sourceIndexAt),
      meanPairDiff(source, grid.boundaryV, 0, 1, sourceIndexAt)
    );
    return Math.max(general, boundary * 0.9);
  }

  function naturalnessScore(image) {
    var samples = new SampleGrid(image.width, image.height, true);
    return scorePairs(image, samples, function (x, y) {
      return y * image.width + x;
    });
  }

  function SharedSetup(source) {
    this.source = source;
    this._gilbert = null;
    this._shuffles = {};
    this._inverseShuffles = {};
  }
  SharedSetup.prototype.gilbert = function () {
    if (!this._gilbert) {
      this._gilbert = gilbertPositions(this.source.width, this.source.height);
    }
    return this._gilbert;
  };
  SharedSetup.prototype.shuffle = function (length, key) {
    var k = length + '|' + key;
    if (!this._shuffles[k]) this._shuffles[k] = md5Shuffle(length, key);
    return this._shuffles[k];
  };
  SharedSetup.prototype.inverseShuffle = function (length, key) {
    var k = length + '|' + key;
    if (!this._inverseShuffles[k]) {
      var shuffle = this.shuffle(length, key);
      var inverse = new Array(length);
      for (var i = 0; i < length; i++) inverse[shuffle[i]] = i;
      this._inverseShuffles[k] = inverse;
    }
    return this._inverseShuffles[k];
  };

  function inverseOf(positions) {
    var inverse = new Array(positions.length);
    for (var i = 0; i < positions.length; i++) inverse[positions[i]] = i;
    return inverse;
  }

  // 逆映射：输出 (x, y) 来自源像素 sourceIndexAt(x, y)
  function buildMapping(source, candidate, shared) {
    var options = candidate.options;
    var w = source.width;
    var h = source.height;
    var mapping = {
      outWidth: w,
      outHeight: h,
      prepare: function () {},
      sourceIndexAt: null,
      previewWidthCap: 144,
    };
    switch (candidate.algorithm) {
      case 'tomato': {
        var times = options.tomatoTimes;
        var inverse = new Map();
        mapping.prepare = function (needed) {
          var wanted = [];
          needed.forEach(function (packed) {
            var y = Math.floor(packed / 100000);
            var x = packed % 100000;
            var p = y * w + x;
            if (!inverse.has(p)) wanted.push(p);
          });
          if (wanted.length === 0) return;
          var marker = new Uint8Array(w * h);
          wanted.forEach(function (p) { marker[p] = 1; });
          var order = shared.gilbert();
          for (var i = 0; i < order.length; i++) {
            if (marker[order[i]] === 1) inverse.set(order[i], i);
          }
        };
        mapping.sourceIndexAt = function (x, y) {
          var n = w * h;
          var base = Math.floor(((Math.sqrt(5) - 1) / 2) * n + 0.5) % n;
          var offset = ((times % n) * base) % n;
          var i = inverse.get(y * w + x);
          return shared.gilbert()[(i + offset) % n];
        };
        break;
      }
      case 'picEncryptRow': {
        var invRow = inverseOf(logisticPositions(options.logisticKey, w).positions);
        mapping.sourceIndexAt = function (x, y) {
          return y * w + invRow[x];
        };
        break;
      }
      case 'picEncryptRowColumn': {
        var key = options.logisticKey;
        function chainSeeds(count, length) {
          var seeds = new Float64Array(count);
          var x = key;
          for (var k = 0; k < count; k++) {
            seeds[k] = x;
            for (var i = 1; i < length; i++) x = 3.9999999 * x * (1 - x);
          }
          return seeds;
        }
        var rowSeeds = chainSeeds(h, w);
        var colSeeds = chainSeeds(w, h);
        var orbit = new Float64Array(Math.max(w, h));
        var rowInverseCache = new Map();
        function rowInverse(y) {
          if (!rowInverseCache.has(y)) {
            rowInverseCache.set(
              y,
              inverseOf(logisticPositions(rowSeeds[y], w).positions)
            );
          }
          return rowInverseCache.get(y);
        }
        function columnInverseAt(i, y) {
          var x = colSeeds[i];
          for (var j = 0; j < h; j++) {
            orbit[j] = x;
            x = 3.9999999 * x * (1 - x);
          }
          var target = orbit[y];
          var rank = 0;
          for (var k = 0; k < h; k++) {
            if (orbit[k] < target || (orbit[k] === target && k < y)) rank++;
          }
          return rank;
        }
        mapping.previewWidthCap = 64;
        mapping.sourceIndexAt = function (x, y) {
          var i = rowInverse(y)[x];
          var j = columnInverseAt(i, y);
          return j * w + i;
        };
        break;
      }
      case 'rowPixel': {
        var xArr = shared.shuffle(w, options.stringKey);
        var invX = shared.inverseShuffle(w, options.stringKey);
        mapping.sourceIndexAt = function (x, y) {
          var i = mod(invX[x] - xArr[y % w], w);
          return y * w + i;
        };
        break;
      }
      case 'perPixel': {
        var pxArr = shared.shuffle(w, options.stringKey);
        var pinvX = shared.inverseShuffle(w, options.stringKey);
        var pyArr = shared.shuffle(h, options.stringKey);
        var pinvY = shared.inverseShuffle(h, options.stringKey);
        mapping.sourceIndexAt = function (x, y) {
          var j = mod(pinvY[y] - pyArr[x % h], h);
          var i = mod(pinvX[x] - pxArr[j % w], w);
          return j * w + i;
        };
        break;
      }
      case 'block':
      case 'robust': {
        var arr = shared.shuffle(32, options.stringKey);
        var inv = shared.inverseShuffle(32, options.stringKey);
        mapping.outWidth = w % 32 > 0 ? w + 32 - (w % 32) : w;
        mapping.outHeight = h % 32 > 0 ? h + 32 - (h % 32) : h;
        mapping.sourceIndexAt = function (x, y) {
          var bw = mapping.outWidth / 32;
          var bh = mapping.outHeight / 32;
          var m1 = inv[Math.floor(x / bw)] * bw + (x % bw);
          var n1 = inv[Math.floor(y / bh)] * bh + (y % bh);
          var j = mod(n1 - arr[Math.floor(x / bw) % 32] * bh, mapping.outHeight);
          var i = mod(m1 - arr[Math.floor(j / bh) % 32] * bw, mapping.outWidth);
          return (j % h) * w + (i % w);
        };
        break;
      }
      default:
        throw new Error('未知算法：' + candidate.algorithm);
    }
    mapping.renderPreview = function (src) {
      var previewWidth = Math.min(mapping.previewWidthCap, mapping.outWidth);
      var previewHeight = Math.max(
        1,
        dartRound((previewWidth * mapping.outHeight) / mapping.outWidth)
      );
      var needed = new Set();
      var py;
      var px;
      for (py = 0; py < previewHeight; py++) {
        var y = Math.floor((py * mapping.outHeight) / previewHeight);
        for (px = 0; px < previewWidth; px++) {
          needed.add(y * 100000 + Math.floor((px * mapping.outWidth) / previewWidth));
        }
      }
      mapping.prepare(needed);
      var rgba = new Uint8ClampedArray(previewWidth * previewHeight * 4);
      for (py = 0; py < previewHeight; py++) {
        var yy = Math.floor((py * mapping.outHeight) / previewHeight);
        for (px = 0; px < previewWidth; px++) {
          var xx = Math.floor((px * mapping.outWidth) / previewWidth);
          var s = mapping.sourceIndexAt(xx, yy) * 4;
          var d = (py * previewWidth + px) * 4;
          rgba[d] = src.rgba[s];
          rgba[d + 1] = src.rgba[s + 1];
          rgba[d + 2] = src.rgba[s + 2];
          rgba[d + 3] = src.rgba[s + 3];
        }
      }
      return makeImage(rgba, previewWidth, previewHeight);
    };
    return mapping;
  }

  function confidenceOf(best, second) {
    var quality = clamp(1 - best / 45, 0, 1);
    var margin =
      second + best <= 0
        ? 1
        : clamp((second - best) / (second + best), 0, 1);
    return clamp(dartRound(100 * (0.55 * quality + 0.45 * margin)), 0, 99);
  }

  function recognizePixels(source, extra, previewCount) {
    previewCount = previewCount == null ? 5 : previewCount;
    if (robustDetectFrame(source) !== null) {
      var params = robustExtractParams(source);
      if (params !== null) {
        var decoded = robustDecrypt(source, '');
        var previewWidth = Math.min(144, decoded.width);
        var candidate = {
          algorithm: 'robust',
          options: normalizeOptions({ stringKey: '' }),
          paramLabelOverride: '参数自动提取 · 免口令',
        };
        return {
          reliable: true,
          ranked: [
            {
              candidate: candidate,
              label: candidateLabel(candidate),
              score: naturalnessScore(decoded),
              confidence: 99,
              preview: resizeBilinear(
                decoded,
                previewWidth,
                Math.max(1, dartRound((previewWidth * decoded.height) / decoded.width))
              ),
            },
          ],
        };
      }
    }
    var allCandidates = recognitionCandidates(extra);
    var robustCandidates = allCandidates.filter(function (c) {
      return c.algorithm === 'robust';
    });
    var candidates = allCandidates.filter(function (c) {
      return c.algorithm !== 'robust';
    });
    var robustPreviews = {};
    var shared = new SharedSetup(source);
    var scored = [];
    var mappings = {};

    function scoreCandidate(candidate) {
      var mapping = buildMapping(source, candidate, shared);
      mappings[dedupeKey(candidate)] = mapping;
      var dense = candidate.algorithm !== 'picEncryptRowColumn';
      var grid = new SampleGrid(mapping.outWidth, mapping.outHeight, dense);
      mapping.prepare(grid.neededPositions());
      var score = scorePairs(source, grid, mapping.sourceIndexAt);
      if (candidate.fromUser) score *= 0.98;
      scored.push({ candidate: candidate, score: score });
    }

    var expensive = candidates.filter(function (c) {
      return c.algorithm === 'picEncryptRowColumn';
    });
    candidates.forEach(function (candidate) {
      if (candidate.algorithm !== 'picEncryptRowColumn') scoreCandidate(candidate);
    });
    scored.sort(function (a, b) { return a.score - b.score; });
    var cheapBest = scored[0].score;
    var cheapSecond = scored.length > 1 ? scored[1].score : cheapBest * 2;
    var cheapDecisive = cheapBest <= 9 && cheapSecond >= cheapBest * 2;
    if (!cheapDecisive) {
      expensive.forEach(scoreCandidate);
      scored.sort(function (a, b) { return a.score - b.score; });
    }

    if (robustDetectFrame(source) !== null) {
      robustCandidates.forEach(function (candidate) {
        try {
          var decoded = robustDecrypt(source, candidate.options.stringKey);
          var pw = Math.min(144, decoded.width);
          robustPreviews[dedupeKey(candidate)] = resizeBilinear(
            decoded,
            pw,
            Math.max(1, dartRound((pw * decoded.height) / decoded.width))
          );
          scored.push({
            candidate: candidate,
            score: naturalnessScore(decoded) * (candidate.fromUser ? 0.98 : 1),
          });
        } catch (e) {
          // 手动密钥还原不了，不是候选
        }
      });
      scored.sort(function (a, b) { return a.score - b.score; });
    }

    var best = scored[0].score;
    var second = scored.length > 1 ? scored[1].score : best * 2;
    var reliable = best <= 22 && second >= best * 1.5;
    var bestConfidence = confidenceOf(best, second);
    var ranked = scored.map(function (entry, i) {
      var preview = null;
      if (i < previewCount) {
        preview =
          robustPreviews[dedupeKey(entry.candidate)] ||
          mappings[dedupeKey(entry.candidate)].renderPreview(source);
      }
      return {
        candidate: entry.candidate,
        label: candidateLabel(entry.candidate),
        score: entry.score,
        confidence:
          i === 0
            ? bestConfidence
            : clamp(
                dartRound((bestConfidence * best) / Math.max(entry.score, 0.001)),
                0,
                99
              ),
        preview: preview,
      };
    });
    return { ranked: ranked, reliable: reliable };
  }

  // -------------------------------------------------- 导出

  var api = {
    ALGORITHMS: ALGORITHMS,
    makeImage: makeImage,
    copyImage: copyImage,
    resizeBilinear: resizeBilinear,
    cropPixels: cropPixels,
    flattenOnWhite: flattenOnWhite,
    md5Hex: md5Hex,
    md5Shuffle: md5Shuffle,
    logisticPositions: logisticPositions,
    gilbertPositions: gilbertPositions,
    processPixels: processPixels,
    robustBlockSize: robustBlockSize,
    robustBorderSize: robustBorderSize,
    robustSeedForKey: robustSeedForKey,
    robustDetectFrame: robustDetectFrame,
    robustExtractParams: robustExtractParams,
    robustEncrypt: robustEncrypt,
    robustDecrypt: robustDecrypt,
    lsbCapacityBytes: lsbCapacityBytes,
    lsbEmbed: lsbEmbed,
    lsbExtract: lsbExtract,
    LSB_FLAG_TOMATO: LSB_FLAG_TOMATO,
    phantomTank: phantomTank,
    compositeOver: compositeOver,
    psnr: psnr,
    PARAM_TOKEN_PREFIX: PARAM_TOKEN_PREFIX,
    encodeParamToken: encodeParamToken,
    decodeParamToken: decodeParamToken,
    recognitionCandidates: recognitionCandidates,
    recognizePixels: recognizePixels,
    naturalnessScore: naturalnessScore,
    candidateLabel: candidateLabel,
  };

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = api;
  }
  global.ImageObfuscator = api;
})(typeof window !== 'undefined' ? window : globalThis);
