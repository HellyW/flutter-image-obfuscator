/// The obfuscation formats supported by this app: six reference
/// formats plus the home-grown robust （抗转发） format.
///
/// The formats follow the widely used conventions implemented by the
/// open-source ObfuscationUtils library (MIT, see NOTICE.md): the same key
/// and the same algorithm produce pixel-identical output, so an image
/// obfuscated by another tool using one of these formats can be restored
/// here and vice versa, provided the image was transferred losslessly.
enum ObfuscationAlgorithm {
  /// 抗转发： BxB tile scramble + per-tile rotate/flip inside a
  /// magenta locator frame that redundantly encodes the parameters
  /// (cells + DCT-QIM). Survives JPEG recompression / downscaling /
  /// small crops and usually needs no key to restore. Key is any
  /// string. See robust.dart.
  robust,

  /// 小番茄: Gilbert space-filling curve traversal + cyclic shift by
  /// round(((sqrt(5) - 1) / 2) * pixelCount). No key; may be applied
  /// multiple times.
  tomato,

  /// PicEncrypt 行列: Logistic-map permutation applied per row (each row
  /// chained from the previous row's last value), then per column.
  /// Key is a decimal in (0, 1).
  picEncryptRowColumn,

  /// PicEncrypt 行: one Logistic-map permutation of the columns applied to
  /// every row. Key is a decimal in (0, 1).
  picEncryptRow,

  /// 行像素: MD5-derived Fisher-Yates permutation, rows shifted by a
  /// row-dependent amount. Key is any string.
  rowPixel,

  /// 逐像素: MD5-derived permutations decide both coordinates of every
  /// pixel. Key is any string.
  perPixel,

  /// 方块: the image is padded (by wrap-around sampling) up to a multiple
  /// of 32 in both dimensions and shuffled as a 32x32 grid of blocks.
  /// Key is any string. Output size may grow.
  block,
}

/// Whether to obfuscate or to restore.
enum ProcessMode { encrypt, decrypt }

/// Which kind of key an algorithm takes; drives the UI.
enum KeyKind { none, logisticDecimal, string }

extension ObfuscationAlgorithmInfo on ObfuscationAlgorithm {
  String get displayName => switch (this) {
    ObfuscationAlgorithm.robust => '抗转发',
    ObfuscationAlgorithm.tomato => '小番茄',
    ObfuscationAlgorithm.picEncryptRowColumn => 'PicEncrypt 行列',
    ObfuscationAlgorithm.picEncryptRow => 'PicEncrypt 行',
    ObfuscationAlgorithm.rowPixel => '行像素',
    ObfuscationAlgorithm.perPixel => '逐像素',
    ObfuscationAlgorithm.block => '方块',
  };

  String get description => switch (this) {
    ObfuscationAlgorithm.robust => '大块瓦片打乱+定位边框，扛微信压缩转发，参数藏边框里免输口令；混淆强度弱于像素级',
    ObfuscationAlgorithm.tomato => '沿 Gilbert 曲线循环移位，无需密钥，可叠加次数',
    ObfuscationAlgorithm.picEncryptRowColumn =>
      'Logistic 混沌映射逐行再逐列置换，密钥为 0–1 小数',
    ObfuscationAlgorithm.picEncryptRow => '同一列置换作用于每一行，密钥为 0–1 小数',
    ObfuscationAlgorithm.rowPixel => 'MD5 派生置换逐行重排，密钥为任意字符串',
    ObfuscationAlgorithm.perPixel => 'MD5 派生置换决定每个像素的去向，密钥为任意字符串',
    ObfuscationAlgorithm.block => '补齐到 32 的倍数后按 32×32 方块网格打乱，尺寸可能变大',
  };

  KeyKind get keyKind => switch (this) {
    ObfuscationAlgorithm.tomato => KeyKind.none,
    ObfuscationAlgorithm.picEncryptRowColumn ||
    ObfuscationAlgorithm.picEncryptRow => KeyKind.logisticDecimal,
    ObfuscationAlgorithm.robust ||
    ObfuscationAlgorithm.rowPixel ||
    ObfuscationAlgorithm.perPixel ||
    ObfuscationAlgorithm.block => KeyKind.string,
  };

  /// Whether encrypting may change the image dimensions.
  bool get mayChangeSize =>
      this == ObfuscationAlgorithm.block || this == ObfuscationAlgorithm.robust;
}

/// Parameters for one obfuscation run. Only the field relevant to the
/// chosen algorithm is consulted.
class ObfuscationOptions {
  const ObfuscationOptions({
    this.tomatoTimes = 1,
    this.logisticKey = 0.666,
    this.stringKey = '0.666',
  });

  /// 小番茄: how many passes to apply in one go. Applying [tomatoTimes]
  /// passes equals shifting by `tomatoTimes * baseOffset (mod N)` along the
  /// Gilbert curve, so it is done in a single pass. Must be >= 1.
  final int tomatoTimes;

  /// PicEncrypt key, a decimal strictly between 0 and 1.
  final double logisticKey;

  /// 行像素 / 逐像素 / 方块 key, any string (may be empty).
  final String stringKey;

  void validateFor(ObfuscationAlgorithm algorithm) {
    switch (algorithm.keyKind) {
      case KeyKind.none:
        if (tomatoTimes < 1) {
          throw ArgumentError.value(tomatoTimes, 'tomatoTimes', '必须至少为 1');
        }
      case KeyKind.logisticDecimal:
        if (!logisticKey.isFinite || logisticKey <= 0 || logisticKey >= 1) {
          throw ArgumentError.value(
            logisticKey,
            'logisticKey',
            '密钥必须是 0 和 1 之间的小数（不含 0 和 1）',
          );
        }
      case KeyKind.string:
        break;
    }
  }
}
