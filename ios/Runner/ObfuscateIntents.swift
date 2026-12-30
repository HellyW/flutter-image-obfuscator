import AppIntents
import Foundation
import UniformTypeIdentifiers

// App Intents for Shortcuts / Siri. Both intents run entirely in the
// background (no Flutter engine, no app launch) using the Swift port in
// Obfuscation.swift, and return a PNG file that Shortcuts can pass to
// "Save to Photo Album", "Copy to Clipboard", "Share", etc.
//
// They live in the main app target on purpose: a separate Share Extension
// target + App Group would complicate signing of the unsigned/sideloaded
// IPA. Availability is guarded to iOS 17+.

@available(iOS 17.0, *)
enum ObfuscationAlgorithmOption: String, AppEnum {
    case tomato
    case picEncryptRowColumn
    case picEncryptRow
    case rowPixel
    case perPixel
    case block

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "混淆算法")
    }

    static var caseDisplayRepresentations: [ObfuscationAlgorithmOption: DisplayRepresentation] {
        [
            .tomato: DisplayRepresentation(title: "小番茄（无需密钥）"),
            .picEncryptRowColumn: DisplayRepresentation(title: "PicEncrypt 行列"),
            .picEncryptRow: DisplayRepresentation(title: "PicEncrypt 行"),
            .rowPixel: DisplayRepresentation(title: "行像素"),
            .perPixel: DisplayRepresentation(title: "逐像素"),
            .block: DisplayRepresentation(title: "方块"),
        ]
    }

    var kind: ObfuscationAlgorithmKind {
        ObfuscationAlgorithmKind(rawValue: rawValue) ?? .tomato
    }
}

@available(iOS 17.0, *)
struct ObfuscateImageIntent: AppIntent {
    static var title: LocalizedStringResource = "混淆图片"
    static var description = IntentDescription(
        "把图片像素打乱生成混淆图，返回 PNG 文件。发送时必须无损传递，二次压缩将无法还原。"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "图片")
    var image: IntentFile

    @Parameter(title: "算法", default: .tomato)
    var algorithm: ObfuscationAlgorithmOption

    @Parameter(title: "密钥", default: "0.666")
    var key: String

    @Parameter(title: "小番茄次数", default: 1)
    var tomatoTimes: Int

    static var parameterSummary: some ParameterSummary {
        Summary("用\(\.$algorithm)混淆\(\.$image)") {
            \.$key
            \.$tomatoTimes
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let png = try Obfuscator.process(
            imageData: image.data,
            algorithm: algorithm.kind,
            encrypt: true,
            key: key,
            tomatoTimes: tomatoTimes
        )
        return .result(
            value: IntentFile(data: png, filename: "obfuscated.png", type: .png)
        )
    }
}

@available(iOS 17.0, *)
struct DeobfuscateImageIntent: AppIntent {
    static var title: LocalizedStringResource = "解密图片"
    static var description = IntentDescription(
        "用相同算法与密钥把混淆图逐像素还原，返回 PNG 文件。"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "混淆图")
    var image: IntentFile

    @Parameter(title: "算法", default: .tomato)
    var algorithm: ObfuscationAlgorithmOption

    @Parameter(title: "密钥", default: "0.666")
    var key: String

    @Parameter(title: "小番茄次数", default: 1)
    var tomatoTimes: Int

    static var parameterSummary: some ParameterSummary {
        Summary("用\(\.$algorithm)解密\(\.$image)") {
            \.$key
            \.$tomatoTimes
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let png = try Obfuscator.process(
            imageData: image.data,
            algorithm: algorithm.kind,
            encrypt: false,
            key: key,
            tomatoTimes: tomatoTimes
        )
        return .result(
            value: IntentFile(data: png, filename: "restored.png", type: .png)
        )
    }
}

@available(iOS 17.0, *)
struct ImageObfuscatorShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ObfuscateImageIntent(),
            phrases: [
                "用\(.applicationName)混淆图片",
                "用\(.applicationName)生成混淆图",
            ],
            shortTitle: "混淆图片",
            systemImageName: "photo.badge.plus"
        )
        AppShortcut(
            intent: DeobfuscateImageIntent(),
            phrases: [
                "用\(.applicationName)解密图片",
                "用\(.applicationName)还原混淆图",
            ],
            shortTitle: "解密图片",
            systemImageName: "photo.badge.checkmark"
        )
    }
}
