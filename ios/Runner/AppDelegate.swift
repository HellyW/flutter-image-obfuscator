import Flutter
import Photos
import UIKit
import UniformTypeIdentifiers
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if let url = launchOptions?[.url] as? URL {
      PlatformBridgeNative.shared.handle(url: url)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if PlatformBridgeNative.shared.handle(url: url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PlatformBridge") {
      PlatformBridgeNative.shared.register(messenger: registrar.messenger())
    }
  }
}

/// Native side of the Dart PlatformBridge: latest screenshot, clipboard
/// image, and the imageobfuscator:// URL scheme (reserved for Shortcuts
/// opening the app at a specific entry).
///
/// Note: iOS apps cannot silently capture other apps' screens. The user
/// takes a system screenshot first; this reads the newest one from the
/// photo library. For a fully automated flow, Shortcuts on iOS 27 can
/// trigger on "screenshot saved" and call the 混淆图片 App Intent instead.
final class PlatformBridgeNative {
  static let shared = PlatformBridgeNative()

  private var channel: FlutterMethodChannel?
  private var pendingEntry: [String: Any?]?

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.hellyw.image_obfuscator/platform",
      binaryMessenger: messenger
    )
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "getLatestScreenshot":
        self.latestScreenshot(result: result)
      case "getClipboardImage":
        result(self.clipboardImage())
      case "detectSensitiveRegions":
        self.detectSensitiveRegions(call: call, result: result)
      case "getInitialEntry":
        let entry = self.pendingEntry
        self.pendingEntry = nil
        result(entry)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  @discardableResult
  func handle(url: URL) -> Bool {
    guard url.scheme == "imageobfuscator" else { return false }
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let query = components?.queryItems ?? []
    func value(_ name: String) -> String? {
      query.first(where: { $0.name == name })?.value
    }
    let entry: [String: Any?] = [
      "mode": value("mode"),
      "entry": value("entry"),
    ]
    if let channel {
      channel.invokeMethod("onEntry", arguments: entry)
    } else {
      pendingEntry = entry
    }
    return true
  }

  // MARK: - Latest screenshot

  private func latestScreenshot(result: @escaping FlutterResult) {
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    switch status {
    case .authorized, .limited:
      fetchLatestScreenshot(result: result)
    case .notDetermined:
      PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] newStatus in
        DispatchQueue.main.async {
          if newStatus == .authorized || newStatus == .limited {
            self?.fetchLatestScreenshot(result: result)
          } else {
            result(FlutterError(
              code: "PERMISSION_DENIED",
              message: "Photo access denied",
              details: nil
            ))
          }
        }
      }
    default:
      result(FlutterError(
        code: "PERMISSION_DENIED",
        message: "Photo access denied",
        details: nil
      ))
    }
  }

  private func fetchLatestScreenshot(result: @escaping FlutterResult) {
    let options = PHFetchOptions()
    options.predicate = NSPredicate(
      format: "(mediaSubtypes & %d) != 0",
      PHAssetMediaSubtype.photoScreenshot.rawValue
    )
    options.sortDescriptors = [
      NSSortDescriptor(key: "creationDate", ascending: false)
    ]
    options.fetchLimit = 1
    let assets = PHAsset.fetchAssets(with: .image, options: options)
    guard let asset = assets.firstObject else {
      result(nil)
      return
    }
    let requestOptions = PHImageRequestOptions()
    requestOptions.isNetworkAccessAllowed = true
    requestOptions.deliveryMode = .highQualityFormat
    requestOptions.isSynchronous = false
    PHImageManager.default().requestImageDataAndOrientation(
      for: asset,
      options: requestOptions
    ) { data, _, _, _ in
      DispatchQueue.main.async {
        guard let data else {
          result(nil)
          return
        }
        result([
          "name": "screenshot.png",
          "bytes": FlutterStandardTypedData(bytes: data),
        ])
      }
    }
  }

  // MARK: - Clipboard

  private func clipboardImage() -> [String: Any?]? {
    let pasteboard = UIPasteboard.general
    if let data = pasteboard.data(forPasteboardType: UTType.png.identifier) {
      return ["name": "clipboard.png", "bytes": FlutterStandardTypedData(bytes: data)]
    }
    if let data = pasteboard.data(forPasteboardType: UTType.jpeg.identifier) {
      return ["name": "clipboard.jpg", "bytes": FlutterStandardTypedData(bytes: data)]
    }
    if let image = pasteboard.image, let data = image.pngData() {
      return ["name": "clipboard.png", "bytes": FlutterStandardTypedData(bytes: data)]
    }
    return nil
  }
}

// MARK: - Smart redaction detection (Vision, fully on-device)

extension PlatformBridgeNative {
  /// Detects faces, text blocks and barcodes with the Vision
  /// framework. Everything runs on-device; no image leaves the
  /// phone. Returns normalised rectangles (0..1, top-left origin)
  /// as [{kind, x, y, w, h, text?}]. Plate / ID classification of
  /// text blocks happens in Dart so iOS and Android agree.
  func detectSensitiveRegions(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
          let data = (args["bytes"] as? FlutterStandardTypedData)?.data,
          let image = UIImage(data: data),
          let cgImage = image.cgImage else {
      result(FlutterError(code: "BAD_IMAGE", message: "无法解码图片", details: nil))
      return
    }
    // Vision works on the raw pixels; honour EXIF orientation so
    // boxes line up with what Flutter displays (bakeOrientation).
    let orientation = CGImagePropertyOrientation(image.imageOrientation)
    DispatchQueue.global(qos: .userInitiated).async {
      var regions: [[String: Any]] = []

      func append(kind: String, box: CGRect, text: String? = nil) {
        // Vision boxes are normalised with a bottom-left origin.
        var entry: [String: Any] = [
          "kind": kind,
          "x": Double(box.origin.x),
          "y": Double(1 - box.origin.y - box.height),
          "w": Double(box.width),
          "h": Double(box.height),
        ]
        if let text { entry["text"] = text }
        regions.append(entry)
      }

      let faceRequest = VNDetectFaceRectanglesRequest { request, _ in
        for observation in request.results as? [VNFaceObservation] ?? [] {
          append(kind: "face", box: observation.boundingBox)
        }
      }
      let textRequest = VNRecognizeTextRequest { request, _ in
        for observation in request.results as? [VNRecognizedTextObservation] ?? [] {
          let text = observation.topCandidates(1).first?.string
          append(kind: "text", box: observation.boundingBox, text: text)
        }
      }
      textRequest.recognitionLevel = .accurate
      textRequest.recognitionLanguages = ["zh-Hans", "en-US"]
      textRequest.usesLanguageCorrection = false
      let barcodeRequest = VNDetectBarcodesRequest { request, _ in
        for observation in request.results as? [VNBarcodeObservation] ?? [] {
          append(kind: "barcode", box: observation.boundingBox)
        }
      }

      let handler = VNImageRequestHandler(
        cgImage: cgImage,
        orientation: orientation,
        options: [:]
      )
      do {
        try handler.perform([faceRequest, textRequest, barcodeRequest])
        DispatchQueue.main.async { result(regions) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(
            code: "DETECT_FAILED",
            message: error.localizedDescription,
            details: nil
          ))
        }
      }
    }
  }
}

extension CGImagePropertyOrientation {
  init(_ orientation: UIImage.Orientation) {
    switch orientation {
    case .up: self = .up
    case .upMirrored: self = .upMirrored
    case .down: self = .down
    case .downMirrored: self = .downMirrored
    case .left: self = .left
    case .leftMirrored: self = .leftMirrored
    case .right: self = .right
    case .rightMirrored: self = .rightMirrored
    @unknown default: self = .up
    }
  }
}
