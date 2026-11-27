// swift-tools-version: 6.4
import PackageDescription

/// 共用的編譯設定：啟用新版併發的漸進式規則
let shared: [SwiftSetting] = [
    .enableUpcomingFeature("ApproachableConcurrency"),
]

let package = Package(
    name: "Judge",
    platforms: [.macOS(.v15)],
    targets: [
        // 與服務商、通訊軟體無關的共用型別
        .target(name: "JudgeCore", swiftSettings: shared),
        // HTTP 傳輸層，不認識 Judge 的概念（只用 Core 的錯誤協定）
        .target(name: "JudgeNet", dependencies: ["JudgeCore"], swiftSettings: shared),
        // Telegram 通訊軟體
        .target(name: "TelegramKit", dependencies: ["JudgeCore", "JudgeNet"], swiftSettings: shared),
        // Anthropic Messages API 格式的模型服務商
        .target(name: "AnthropicKit", dependencies: ["JudgeCore", "JudgeNet"], swiftSettings: shared),
        // 設定、組裝、對話迴圈（放 library 才測得到）
        .target(
            name: "JudgeRuntime",
            dependencies: ["JudgeCore", "TelegramKit", "AnthropicKit"],
            swiftSettings: shared,
        ),
        // 進入點，只負責呼叫 JudgeRuntime
        .executableTarget(name: "Judge", dependencies: ["JudgeRuntime"], swiftSettings: shared),
        // 測試用的假物件（假的 HTTP 傳輸、假的通訊軟體和模型）
        .target(name: "JudgeTestSupport", dependencies: ["JudgeCore", "JudgeNet"], swiftSettings: shared),

        .testTarget(name: "JudgeCoreTests", dependencies: ["JudgeCore"], swiftSettings: shared),
        .testTarget(name: "JudgeNetTests", dependencies: ["JudgeNet", "JudgeTestSupport"], swiftSettings: shared),
        .testTarget(
            name: "TelegramKitTests", dependencies: ["TelegramKit", "JudgeTestSupport"], swiftSettings: shared),
        .testTarget(
            name: "AnthropicKitTests", dependencies: ["AnthropicKit", "JudgeTestSupport"], swiftSettings: shared),
        .testTarget(
            name: "JudgeRuntimeTests", dependencies: ["JudgeRuntime", "JudgeTestSupport"], swiftSettings: shared),
    ]
)
