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
        // ---- 通用元件：跟 Judge 無關，整包搬去別的專案也能用 ----
        // 基礎材料：錯誤描述、log、文字處理、任意 JSON
        .target(name: "Foundry", swiftSettings: shared),
        // HTTP：請求、重試、JSON 編解碼
        .target(name: "HTTPKit", dependencies: ["Foundry"], swiftSettings: shared),

        // ---- 外部服務的 SDK：各自獨立，不知道 Judge 的存在 ----
        .target(name: "AnthropicKit", dependencies: ["Foundry", "HTTPKit"], swiftSettings: shared),
        .target(name: "TelegramKit", dependencies: ["Foundry", "HTTPKit"], swiftSettings: shared),

        // ---- Judge 本體：裡面用資料夾分 Core / Runtime / Adapters ----
        // Adapters 負責把外部 SDK 接到 Core 的協定上，SDK 本身不用認識 Judge
        .target(
            name: "Judge",
            dependencies: ["Foundry", "HTTPKit", "AnthropicKit", "TelegramKit"],
            swiftSettings: shared,
        ),
        // 進入點，只負責呼叫 Judge
        .executableTarget(name: "JudgeCLI", dependencies: ["Judge"], swiftSettings: shared),

        // ---- 測試 ----
        // 測試用的假物件（假的 HTTP 傳輸、假的通訊軟體和模型）
        .target(name: "TestSupport", dependencies: ["Foundry", "HTTPKit", "Judge"], swiftSettings: shared),

        .testTarget(name: "FoundryTests", dependencies: ["Foundry"], swiftSettings: shared),
        .testTarget(name: "HTTPKitTests", dependencies: ["HTTPKit", "TestSupport"], swiftSettings: shared),
        .testTarget(
            name: "AnthropicKitTests", dependencies: ["AnthropicKit", "TestSupport"], swiftSettings: shared),
        .testTarget(
            name: "TelegramKitTests", dependencies: ["TelegramKit", "TestSupport"], swiftSettings: shared),
        .testTarget(name: "JudgeTests", dependencies: ["Judge", "TestSupport"], swiftSettings: shared),
    ]
)
