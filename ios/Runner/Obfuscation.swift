import CoreGraphics
import CryptoKit
import Foundation
import UIKit

// Swift port of the Dart obfuscation layer (lib/obfuscation), used by the
// App Intents so Shortcuts can process an image in the background without
// launching the Flutter engine. The formulas must stay pixel-identical to
// the Dart implementation; both sides are pinned by the golden vectors in
// test/golden_vectors.json (see GoldenVectors below).
//
// Note: pixels pass through a premultiplied-alpha CGContext, so
// semi-transparent pixels may differ by rounding from the Dart path.
// Screenshots and ordinary photos are opaque and unaffected.

enum ObfuscationAlgorithmKind: String, CaseIterable {
    case tomato
    case picEncryptRowColumn
    case picEncryptRow
    case rowPixel
    case perPixel
    case block
}

enum ObfuscationError: Error, LocalizedError {
    case invalidImage
    case invalidKey(String)
    case encodeFailed

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法解码这张图片"
        case .invalidKey(let message):
            return message
        case .encodeFailed:
            return "生成 PNG 失败"
        }
    }
}

struct RGBAImage {
    var pixels: [UInt8] // RGBA, row-major
    var width: Int
    var height: Int
}

enum Obfuscator {
    /// Decodes image data, applies the algorithm, returns PNG data.
    static func process(
        imageData: Data,
        algorithm: ObfuscationAlgorithmKind,
        encrypt: Bool,
        key: String,
        tomatoTimes: Int
    ) throws -> Data {
        let source = try decode(imageData)
        let result = try processPixels(
            source,
            algorithm: algorithm,
            encrypt: encrypt,
            key: key,
            tomatoTimes: tomatoTimes
        )
        return try encodePNG(result)
    }

    static func processPixels(
        _ src: RGBAImage,
        algorithm: ObfuscationAlgorithmKind,
        encrypt: Bool,
        key: String,
        tomatoTimes: Int
    ) throws -> RGBAImage {
        switch algorithm {
        case .tomato:
            guard tomatoTimes >= 1 else {
                throw ObfuscationError.invalidKey("次数必须至少为 1")
            }
            return tomato(src, encrypt: encrypt, times: tomatoTimes)
        case .picEncryptRowColumn, .picEncryptRow:
            guard let value = Double(key.trimmingCharacters(in: .whitespaces)),
                  value > 0, value < 1 else {
                throw ObfuscationError.invalidKey("密钥必须是 0 和 1 之间的小数，例如 0.666")
            }
            return algorithm == .picEncryptRow
                ? picEncryptRow(src, encrypt: encrypt, key: value)
                : picEncryptRowColumn(src, encrypt: encrypt, key: value)
        case .rowPixel:
            return rowPixel(src, encrypt: encrypt, key: key)
        case .perPixel:
            return perPixel(src, encrypt: encrypt, key: key)
        case .block:
            return block(src, encrypt: encrypt, key: key)
        }
    }

    // MARK: - Codec

    static func decode(_ data: Data) throws -> RGBAImage {
        guard let image = UIImage(data: data) else {
            throw ObfuscationError.invalidImage
        }
        // UIImage.size already accounts for EXIF orientation.
        let width = Int(image.size.width.rounded())
        let height = Int(image.size.height.rounded())
        guard width > 0, height > 0 else {
            throw ObfuscationError.invalidImage
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = pixels.withUnsafeMutableBytes({ buffer in
            CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        }) else {
            throw ObfuscationError.invalidImage
        }
        // Flip vertically so row 0 is the top row.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        UIGraphicsPopContext()
        return RGBAImage(pixels: pixels, width: width, height: height)
    }

    static func encodePNG(_ image: RGBAImage) throws -> Data {
        var pixels = image.pixels
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let cgImage: CGImage? = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return nil }
            return context.makeImage()
        }
        guard let cgImage, let data = UIImage(cgImage: cgImage).pngData() else {
            throw ObfuscationError.encodeFailed
        }
        return data
    }

    // MARK: - Shared permutation generators

    /// MD5-derived Fisher-Yates shuffle: for i from length-1 down to 1,
    /// swap partner is int(md5("\(key)\(i)").hex.prefix(7), radix: 16)
    /// modulo (i + 1).
    static func md5Shuffle(_ length: Int, key: String) -> [Int] {
        var arr = Array(0..<length)
        guard length > 1 else { return arr }
        for i in stride(from: length - 1, through: 1, by: -1) {
            let digest = Insecure.MD5.hash(data: Data("\(key)\(i)".utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            let rand = (Int(hex.prefix(7), radix: 16) ?? 0) % (i + 1)
            arr.swapAt(rand, i)
        }
        return arr
    }

    /// Logistic-map permutation: v[0] = x1, v[i] = 3.9999999*v[i-1]*(1-v[i-1]);
    /// indices sorted by value ascending, ties by smaller index.
    static func logisticPositions(
        _ x1: Double,
        _ n: Int
    ) -> (positions: [Int], lastValue: Double) {
        var values = [Double](repeating: 0, count: n)
        var x = x1
        if n > 0 {
            values[0] = x
            for i in 1..<n {
                x = 3.9999999 * x * (1 - x)
                values[i] = x
            }
        }
        let positions = Array(0..<n).sorted { a, b in
            values[a] != values[b] ? values[a] < values[b] : a < b
        }
        return (positions, n == 0 ? x1 : values[n - 1])
    }

    private static func copyPixel(
        _ out: inout [UInt8],
        _ outIndex: Int,
        _ src: [UInt8],
        _ srcIndex: Int
    ) {
        let o = outIndex * 4
        let s = srcIndex * 4
        out[o] = src[s]
        out[o + 1] = src[s + 1]
        out[o + 2] = src[s + 2]
        out[o + 3] = src[s + 3]
    }

    // MARK: - 小番茄

    static func tomato(_ src: RGBAImage, encrypt: Bool, times: Int) -> RGBAImage {
        let n = src.width * src.height
        let positions = gilbertPositions(width: src.width, height: src.height)
        let baseOffset = Int(((sqrt(5.0) - 1) / 2 * Double(n) + 0.5).rounded(.down)) % n
        let offset = (times % n) * baseOffset % n
        var out = [UInt8](repeating: 0, count: src.pixels.count)
        for i in 0..<n {
            let shifted = positions[(i + offset) % n]
            if encrypt {
                copyPixel(&out, shifted, src.pixels, positions[i])
            } else {
                copyPixel(&out, positions[i], src.pixels, shifted)
            }
        }
        return RGBAImage(pixels: out, width: src.width, height: src.height)
    }

    static func gilbertPositions(width: Int, height: Int) -> [Int] {
        var positions = [Int](repeating: 0, count: width * height)
        var pos = 0

        func floorDiv2(_ a: Int) -> Int {
            // Floor division by 2 (Swift / truncates toward zero).
            a >= 0 ? a / 2 : -((-a + 1) / 2)
        }
        func signum(_ a: Int) -> Int { a > 0 ? 1 : (a < 0 ? -1 : 0) }

        func generate(_ x: Int, _ y: Int, _ ax: Int, _ ay: Int, _ bx: Int, _ by: Int) {
            let w = abs(ax + ay)
            let h = abs(bx + by)
            let dax = signum(ax)
            let day = signum(ay)
            let dbx = signum(bx)
            let dby = signum(by)
            if h == 1 {
                var cx = x
                var cy = y
                for _ in 0..<w {
                    positions[pos] = cx + cy * width
                    pos += 1
                    cx += dax
                    cy += day
                }
                return
            }
            if w == 1 {
                var cx = x
                var cy = y
                for _ in 0..<h {
                    positions[pos] = cx + cy * width
                    pos += 1
                    cx += dbx
                    cy += dby
                }
                return
            }
            var ax2 = floorDiv2(ax)
            var ay2 = floorDiv2(ay)
            var bx2 = floorDiv2(bx)
            var by2 = floorDiv2(by)
            let w2 = abs(ax2 + ay2)
            let h2 = abs(bx2 + by2)
            if 2 * w > 3 * h {
                if (w2 & 1) == 1 && w > 2 {
                    ax2 += dax
                    ay2 += day
                }
                generate(x, y, ax2, ay2, bx, by)
                generate(x + ax2, y + ay2, ax - ax2, ay - ay2, bx, by)
            } else {
                if (h2 & 1) == 1 && h > 2 {
                    bx2 += dbx
                    by2 += dby
                }
                generate(x, y, bx2, by2, ax2, ay2)
                generate(x + bx2, y + by2, ax, ay, bx - bx2, by - by2)
                generate(
                    x + (ax - dax) + (bx2 - dbx),
                    y + (ay - day) + (by2 - dby),
                    -bx2, -by2, -(ax - ax2), -(ay - ay2)
                )
            }
        }

        if width >= height {
            generate(0, 0, width, 0, 0, height)
        } else {
            generate(0, 0, 0, height, width, 0)
        }
        return positions
    }

    // MARK: - PicEncrypt

    static func picEncryptRow(_ src: RGBAImage, encrypt: Bool, key: Double) -> RGBAImage {
        let w = src.width
        let h = src.height
        let positions = logisticPositions(key, w).positions
        var out = [UInt8](repeating: 0, count: src.pixels.count)
        for i in 0..<w {
            let m = positions[i]
            for j in 0..<h {
                if encrypt {
                    copyPixel(&out, i + j * w, src.pixels, m + j * w)
                } else {
                    copyPixel(&out, m + j * w, src.pixels, i + j * w)
                }
            }
        }
        return RGBAImage(pixels: out, width: w, height: h)
    }

    static func picEncryptRowColumn(
        _ src: RGBAImage,
        encrypt: Bool,
        key: Double
    ) -> RGBAImage {
        let w = src.width
        let h = src.height

        func rowPass(_ input: [UInt8], inverse: Bool) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: input.count)
            var x = key
            for j in 0..<h {
                let result = logisticPositions(x, w)
                x = result.lastValue
                let offset = j * w
                for i in 0..<w {
                    if !inverse {
                        copyPixel(&out, i + offset, input, result.positions[i] + offset)
                    } else {
                        copyPixel(&out, result.positions[i] + offset, input, i + offset)
                    }
                }
            }
            return out
        }

        func columnPass(_ input: [UInt8], inverse: Bool) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: input.count)
            var x = key
            for i in 0..<w {
                let result = logisticPositions(x, h)
                x = result.lastValue
                for j in 0..<h {
                    if !inverse {
                        copyPixel(&out, i + j * w, input, i + result.positions[j] * w)
                    } else {
                        copyPixel(&out, i + result.positions[j] * w, input, i + j * w)
                    }
                }
            }
            return out
        }

        let result = encrypt
            ? columnPass(rowPass(src.pixels, inverse: false), inverse: false)
            : rowPass(columnPass(src.pixels, inverse: true), inverse: true)
        return RGBAImage(pixels: result, width: w, height: h)
    }

    // MARK: - 行像素 / 逐像素 / 方块

    static func rowPixel(_ src: RGBAImage, encrypt: Bool, key: String) -> RGBAImage {
        let w = src.width
        let h = src.height
        let xArray = md5Shuffle(w, key: key)
        var out = [UInt8](repeating: 0, count: src.pixels.count)
        for i in 0..<w {
            for j in 0..<h {
                let m = xArray[(xArray[j % w] + i) % w]
                if encrypt {
                    copyPixel(&out, i + j * w, src.pixels, m + j * w)
                } else {
                    copyPixel(&out, m + j * w, src.pixels, i + j * w)
                }
            }
        }
        return RGBAImage(pixels: out, width: w, height: h)
    }

    static func perPixel(_ src: RGBAImage, encrypt: Bool, key: String) -> RGBAImage {
        let w = src.width
        let h = src.height
        let xArray = md5Shuffle(w, key: key)
        let yArray = md5Shuffle(h, key: key)
        var out = [UInt8](repeating: 0, count: src.pixels.count)
        for i in 0..<w {
            for j in 0..<h {
                let m = xArray[(xArray[j % w] + i) % w]
                let n = yArray[(yArray[m % h] + j) % h]
                if encrypt {
                    copyPixel(&out, i + j * w, src.pixels, m + n * w)
                } else {
                    copyPixel(&out, m + n * w, src.pixels, i + j * w)
                }
            }
        }
        return RGBAImage(pixels: out, width: w, height: h)
    }

    static func block(_ src: RGBAImage, encrypt: Bool, key: String) -> RGBAImage {
        let xBlockCount = 32
        let yBlockCount = 32
        let w = src.width
        let h = src.height
        let xArray = md5Shuffle(xBlockCount, key: key)
        let yArray = md5Shuffle(yBlockCount, key: key)
        let newWidth = w % xBlockCount > 0 ? w + xBlockCount - w % xBlockCount : w
        let newHeight = h % yBlockCount > 0 ? h + yBlockCount - h % yBlockCount : h
        let blockWidth = newWidth / xBlockCount
        let blockHeight = newHeight / yBlockCount
        var out = [UInt8](repeating: 0, count: newWidth * newHeight * 4)
        for i in 0..<newWidth {
            for j in 0..<newHeight {
                var n = j
                var m = (xArray[(n / blockHeight) % xBlockCount] * blockWidth + i) % newWidth
                m = xArray[m / blockWidth] * blockWidth + m % blockWidth
                n = (yArray[(m / blockWidth) % yBlockCount] * blockHeight + n) % newHeight
                n = yArray[n / blockHeight] * blockHeight + n % blockHeight
                if encrypt {
                    copyPixel(&out, i + j * newWidth, src.pixels, (m % w) + (n % h) * w)
                } else {
                    copyPixel(&out, m + n * newWidth, src.pixels, (i % w) + (j % h) * w)
                }
            }
        }
        return RGBAImage(pixels: out, width: newWidth, height: newHeight)
    }
}

// MARK: - Golden vectors (shared with Dart tests)

/// Expected red-channel pixel identities for a 4x3 image with ids 0...11,
/// key "0.666" / 0.666, tomato times 1. Source of truth:
/// test/golden_vectors.json — keep the three copies in sync.
enum GoldenVectors {
    static let tomato4x3 = [9, 10, 4, 8, 7, 11, 5, 1, 6, 2, 3, 0]
    static let picEncryptRow4x3 = [2, 0, 1, 3, 6, 4, 5, 7, 10, 8, 9, 11]
    static let picEncryptRowColumn4x3 = [9, 10, 1, 7, 2, 0, 4, 8, 5, 6, 11, 3]
    static let rowPixel4x3 = [3, 0, 2, 1, 5, 7, 4, 6, 8, 10, 9, 11]
    static let perPixel4x3 = [3, 0, 10, 5, 1, 11, 8, 6, 4, 2, 9, 7]

    /// Debug self-check; returns true when every vector matches. Not run
    /// automatically — call from a test or a debug build to verify the
    /// Swift port has not drifted from the Dart implementation.
    static func verify() -> Bool {
        var pixels = [UInt8](repeating: 0, count: 4 * 3 * 4)
        for i in 0..<12 {
            pixels[i * 4] = UInt8(i)
            pixels[i * 4 + 3] = 255
        }
        let src = RGBAImage(pixels: pixels, width: 4, height: 3)
        func ids(_ image: RGBAImage) -> [Int] {
            (0..<image.width * image.height).map { Int(image.pixels[$0 * 4]) }
        }
        return ids(Obfuscator.tomato(src, encrypt: true, times: 1)) == tomato4x3
            && ids(Obfuscator.picEncryptRow(src, encrypt: true, key: 0.666))
                == picEncryptRow4x3
            && ids(Obfuscator.picEncryptRowColumn(src, encrypt: true, key: 0.666))
                == picEncryptRowColumn4x3
            && ids(Obfuscator.rowPixel(src, encrypt: true, key: "0.666"))
                == rowPixel4x3
            && ids(Obfuscator.perPixel(src, encrypt: true, key: "0.666"))
                == perPixel4x3
    }
}
