// 网页解码器 JS 算法对拍测试（Node 运行：node web/test.mjs）
//
// 1. test/golden_vectors.json：与 Dart / Swift 共用同一组向量，断言
//    JS 版加密结果红通道逐像素一致。
// 2. web/fixtures.json：Dart 实现生成的样例（全算法加密结果、抗转发
//    无损 / JPEG75 / 缩放50%+JPEG75、LSB 隐写、幻影坦克），断言
//    JS 版加密逐像素一致、解密精确还原、抗转发近似还原 PSNR 达标。
// 3. 自动识别：各算法样例应把正确参数排第一。
// 4. 参数口令往返 + 链接 ?p= 解析。
import { readFileSync } from 'node:fs';
import { gunzipSync } from 'node:zlib';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const IO = require('./obfuscation.js');

let passed = 0;
let failed = 0;
function check(name, condition, detail = '') {
  if (condition) {
    passed++;
    console.log('ok -', name);
  } else {
    failed++;
    console.error('FAIL -', name, detail);
  }
}

function unpack(packed) {
  const rgba = gunzipSync(Buffer.from(packed.rgbaGzipB64, 'base64'));
  return IO.makeImage(new Uint8ClampedArray(rgba), packed.width, packed.height);
}

function pixelsEqual(a, b) {
  if (a.width !== b.width || a.height !== b.height) return false;
  for (let i = 0; i < a.rgba.length; i++) {
    if (a.rgba[i] !== b.rgba[i]) return false;
  }
  return true;
}

// ---------------------------------------------------------- golden vectors
const golden = JSON.parse(
  readFileSync(new URL('../test/golden_vectors.json', import.meta.url), 'utf8')
);
{
  const { width, height, pixelIdsRowMajor } = golden.image;
  const rgba = new Uint8ClampedArray(width * height * 4);
  pixelIdsRowMajor.forEach((id, i) => {
    rgba[i * 4] = id;
    rgba[i * 4 + 3] = 255;
  });
  const src = IO.makeImage(rgba, width, height);
  const cases = {
    tomato: ['tomato', { tomatoTimes: golden.tomatoTimes }],
    picEncryptRow: ['picEncryptRow', { logisticKey: Number(golden.key) }],
    picEncryptRowColumn: [
      'picEncryptRowColumn',
      { logisticKey: Number(golden.key) },
    ],
    rowPixel: ['rowPixel', { stringKey: golden.key }],
    perPixel: ['perPixel', { stringKey: golden.key }],
  };
  for (const [name, [algorithm, options]] of Object.entries(cases)) {
    const out = IO.processPixels(src, algorithm, 'encrypt', options);
    const reds = [];
    for (let i = 0; i < width * height; i++) reds.push(out.rgba[i * 4]);
    check(
      `golden ${name}`,
      JSON.stringify(reds) ===
        JSON.stringify(golden.expectedRedChannelIds[name]),
      `got ${reds} want ${golden.expectedRedChannelIds[name]}`
    );
    const back = IO.processPixels(out, algorithm, 'decrypt', options);
    check(`golden ${name} roundtrip`, pixelsEqual(back, src));
  }
}

// ---------------------------------------------------------- MD5 sanity
check('md5 empty', IO.md5Hex('') === 'd41d8cd98f00b204e9800998ecf8427e');
check('md5 abc', IO.md5Hex('abc') === '900150983cd24fb0d6963f7d28e17f72');
check(
  'md5 long',
  IO.md5Hex('abcdefghijklmnopqrstuvwxyz') ===
    'c3fcd3d76192e4007dfb496cca67e13b'
);

// ---------------------------------------------------------- Dart fixtures
const fixtures = JSON.parse(
  readFileSync(new URL('./fixtures.json', import.meta.url), 'utf8')
);
const small = unpack(fixtures.smallOriginal);
const fixtureCases = {
  tomato1: ['tomato', { tomatoTimes: 1 }],
  tomato3: ['tomato', { tomatoTimes: 3 }],
  picRowColumn: ['picEncryptRowColumn', { logisticKey: 0.114514 }],
  picRow: ['picEncryptRow', { logisticKey: 0.5 }],
  rowPixel: ['rowPixel', { stringKey: 'hello 密钥' }],
  perPixel: ['perPixel', { stringKey: '' }],
  block: ['block', { stringKey: '0.114514' }],
};
for (const [name, [algorithm, options]] of Object.entries(fixtureCases)) {
  const dartEncrypted = unpack(fixtures.encrypted[name]);
  const jsEncrypted = IO.processPixels(small, algorithm, 'encrypt', options);
  check(`fixture ${name} encrypt pixel-exact`, pixelsEqual(jsEncrypted, dartEncrypted));
  const jsDecrypted = IO.processPixels(dartEncrypted, algorithm, 'decrypt', options);
  // 方块解密保留补齐尺寸，比较原图区域
  const restored =
    jsDecrypted.width === small.width && jsDecrypted.height === small.height
      ? jsDecrypted
      : IO.cropPixels(jsDecrypted, 0, 0, small.width, small.height);
  check(`fixture ${name} decrypt restores`, pixelsEqual(restored, small));
}

// 抗转发：无损逐像素、JPEG/缩放近似还原
const robustOriginal = unpack(fixtures.robustOriginal);
const robust = unpack(fixtures.robust);
{
  const jsRobust = IO.robustEncrypt(robustOriginal, '0.666');
  check('robust encrypt pixel-exact vs Dart', pixelsEqual(jsRobust, robust));
  const restored = IO.robustDecrypt(robust, '');
  check('robust lossless restore pixel-exact', pixelsEqual(restored, robustOriginal));

  const jpeg = unpack(fixtures.robustJpeg75);
  const restoredJpeg = IO.robustDecrypt(jpeg, '');
  const psnrJpeg = IO.psnr(robustOriginal, restoredJpeg);
  check(
    'robust JPEG75 restore PSNR',
    psnrJpeg > 30,
    `psnr=${psnrJpeg.toFixed(2)} dart=${fixtures.dartRestoredJpeg75Psnr.toFixed(2)}`
  );
  console.log(
    `  robust JPEG75 PSNR js=${psnrJpeg.toFixed(2)} dart=${fixtures.dartRestoredJpeg75Psnr.toFixed(2)}`
  );

  const scaled = unpack(fixtures.robustScaled50Jpeg75);
  const restoredScaled = IO.robustDecrypt(scaled, '');
  const psnrScaled = IO.psnr(robustOriginal, restoredScaled);
  check(
    'robust scale50+JPEG75 restore PSNR',
    psnrScaled > 22,
    `psnr=${psnrScaled.toFixed(2)} dart=${fixtures.dartRestoredScaledPsnr.toFixed(2)}`
  );
  console.log(
    `  robust scaled PSNR js=${psnrScaled.toFixed(2)} dart=${fixtures.dartRestoredScaledPsnr.toFixed(2)}`
  );

  const params = IO.robustExtractParams(jpeg);
  check(
    'robust params extracted from JPEG sample',
    params !== null && params.width === 512 && params.height === 384
  );
}

// LSB 隐写 + 幻影坦克
{
  const stego = unpack(fixtures.stego);
  const { payload, flags } = IO.lsbExtract(stego);
  check(
    'lsb extract Dart sample',
    Buffer.from(payload).toString('base64') === fixtures.stegoPayloadB64 &&
      flags === 1
  );
  const cover = IO.makeImage(new Uint8ClampedArray(64 * 64 * 4).fill(200), 64, 64);
  const embedded = IO.lsbEmbed(cover, new TextEncoder().encode('abc'), 0);
  const back = IO.lsbExtract(embedded);
  check('lsb embed/extract roundtrip', new TextDecoder().decode(back.payload) === 'abc');
  let threw = false;
  try {
    IO.lsbExtract(cover);
  } catch {
    threw = true;
  }
  check('lsb extract non-stego throws', threw);

  const phantom = unpack(fixtures.phantom);
  const onWhite = IO.compositeOver(phantom, 255);
  const onBlack = IO.compositeOver(phantom, 0);
  check(
    'phantom white/black differ',
    !pixelsEqual(onWhite, onBlack) && onWhite.width === phantom.width
  );
}

// ---------------------------------------------------------- 自动识别
{
  // 用大图场景逐算法混淆后识别（默认参数在候选集内）
  const sceneImg = robustOriginal;
  const cases = [
    ['tomato', { tomatoTimes: 2 }],
    ['picEncryptRowColumn', { logisticKey: 0.666 }],
    ['picEncryptRow', { logisticKey: 0.114514 }],
    ['rowPixel', { stringKey: '0.666' }],
    ['perPixel', { stringKey: '0.114514' }],
    ['block', { stringKey: '0.666' }],
  ];
  for (const [algorithm, options] of cases) {
    const scrambled = IO.processPixels(sceneImg, algorithm, 'encrypt', options);
    const outcome = IO.recognizePixels(scrambled);
    const best = outcome.ranked[0];
    check(
      `recognize ${algorithm}`,
      best.candidate.algorithm === algorithm && outcome.reliable,
      `best=${best.label} score=${best.score.toFixed(2)} reliable=${outcome.reliable}`
    );
  }
  const outcome = IO.recognizePixels(unpack(fixtures.robustJpeg75));
  check(
    'recognize robust JPEG sample',
    outcome.ranked[0].candidate.algorithm === 'robust' && outcome.reliable
  );
}

// ---------------------------------------------------------- 参数口令
{
  const token = IO.encodeParamToken({
    mode: 'decrypt',
    algorithm: 'perPixel',
    tomatoTimes: 1,
    logisticKey: 0.666,
    stringKey: '密钥 abc',
  });
  const parsed = IO.decodeParamToken(`看这张图，口令是 ${token} 别外传`);
  check(
    'token roundtrip in chat text',
    parsed !== null &&
      parsed.algorithm === 'perPixel' &&
      parsed.stringKey === '密钥 abc' &&
      parsed.mode === 'decrypt'
  );
  const link = `https://hellyw.github.io/flutter-image-obfuscator/?p=${token.slice(
    IO.PARAM_TOKEN_PREFIX.length
  )}`;
  const fromLink = IO.decodeParamToken(link);
  check(
    'token from ?p= link',
    fromLink !== null && fromLink.stringKey === '密钥 abc'
  );
  check('token garbage rejected', IO.decodeParamToken('hello world') === null);
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed === 0 ? 0 : 1);
