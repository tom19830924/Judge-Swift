// swift-tools-version: 6.4
import PackageDescription

/// 共用的編譯設定：啟用新版併發的漸進式規則
let shared: [SwiftSetting] = [
    .enableUpcomingFeature("ApproachableConcurrency")
]

let package = Package(
    name: "Judge",
    platforms: [.macOS(.v15)],
    // products 是這個 package 對外提供的東西：executable 是可以執行的指令，
    // library 是別的 package 可以 import 的模組。沒列進來的 target 只有內部用得到。
    products: [
        .executable(name: "judge", targets: ["JudgeCLI"]),
        .library(name: "JudgeKit", targets: ["JudgeKit"]),
        // 通用元件單獨提供，換個專案也能只拿這兩個
        .library(name: "Foundry", targets: ["Foundry"]),
        .library(name: "HTTPKit", targets: ["HTTPKit"]),
        .library(name: "SQLiteKit", targets: ["SQLiteKit"]),
        .library(name: "AnthropicKit", targets: ["AnthropicKit"]),
        .library(name: "OpenAIKit", targets: ["OpenAIKit"]),
        .library(name: "GeminiKit", targets: ["GeminiKit"]),
        .library(name: "TelegramKit", targets: ["TelegramKit"]),
    ],
    targets: [
        // ---- 通用元件：跟 Judge 無關，整包搬去別的專案也能用 ----
        // 基礎材料：錯誤描述、log、文字處理、任意 JSON
        .target(name: "Foundry", swiftSettings: shared),
        // HTTP：請求、重試、JSON 編解碼
        .target(name: "HTTPKit", dependencies: ["Foundry"], swiftSettings: shared),
        // SQLite 的薄包裝，用系統內建的 libsqlite3
        .target(name: "SQLiteKit", swiftSettings: shared, linkerSettings: [.linkedLibrary("sqlite3")]),

        // ---- 外部服務的 SDK：各自獨立，不知道 Judge 的存在 ----
        .target(name: "AnthropicKit", dependencies: ["Foundry", "HTTPKit"], swiftSettings: shared),
        .target(name: "OpenAIKit", dependencies: ["Foundry", "HTTPKit"], swiftSettings: shared),
        .target(name: "GeminiKit", dependencies: ["Foundry", "HTTPKit"], swiftSettings: shared),
        .target(name: "TelegramKit", dependencies: ["Foundry", "HTTPKit"], swiftSettings: shared),

        // ---- Judge 本體：裡面用資料夾分 Core / Runtime / Adapters ----
        // Adapters 負責把外部 SDK 接到 Core 的協定上，SDK 本身不用認識 Judge
        .target(
            name: "JudgeKit",
            dependencies: [
                "Foundry", "HTTPKit", "SQLiteKit", "AnthropicKit", "OpenAIKit", "GeminiKit", "TelegramKit",
            ],
            swiftSettings: shared,
        ),
        // 進入點，只負責呼叫 JudgeKit。邏輯放 library 才測得到，所以這裡只有幾行。
        .executableTarget(name: "JudgeCLI", dependencies: ["JudgeKit"], swiftSettings: shared),

        // ---- 測試 ----
        // 測試用的假物件（假的 HTTP 傳輸、假的通訊軟體和模型）
        .target(
            name: "TestSupport", dependencies: ["Foundry", "HTTPKit", "JudgeKit"], swiftSettings: shared),

        .testTarget(name: "FoundryTests", dependencies: ["Foundry"], swiftSettings: shared),
        .testTarget(name: "HTTPKitTests", dependencies: ["HTTPKit", "TestSupport"], swiftSettings: shared),
        .testTarget(name: "SQLiteKitTests", dependencies: ["SQLiteKit"], swiftSettings: shared),
        .testTarget(
            name: "AnthropicKitTests", dependencies: ["AnthropicKit", "TestSupport"], swiftSettings: shared),
        .testTarget(
            name: "OpenAIKitTests", dependencies: ["OpenAIKit", "TestSupport"], swiftSettings: shared),
        .testTarget(
            name: "GeminiKitTests", dependencies: ["GeminiKit", "TestSupport"], swiftSettings: shared),
        .testTarget(
            name: "TelegramKitTests", dependencies: ["TelegramKit", "TestSupport"], swiftSettings: shared),
        .testTarget(name: "JudgeKitTests", dependencies: ["JudgeKit", "TestSupport"], swiftSettings: shared),
    ]
)
