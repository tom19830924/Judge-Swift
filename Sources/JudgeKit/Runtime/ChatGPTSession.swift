import Foundation
import Foundry
import OpenAIKit

/// 一個用 ChatGPT 帳號登入的 provider 的 token：從檔案讀、快過期時換新、換到的存回去。
///
/// token 檔在代理人資料夾（`<provider id>.auth.json`），由 `judge login` 寫入，不進版控。
/// **每次換新都會拿到新的 refresh token**，舊的可能就不能用了，所以換完一定馬上存。
public actor ChatGPTSession {
    let path: String
    /// 沒登入或登入失效時，告訴用戶要打哪個指令
    let loginCommand: String
    let auth: ChatGPTAuth
    let now: @Sendable () -> Date
    private var cached: ChatGPTTokens?
    /// 正在換新的那一次。同時有好幾個請求要換時共用它，
    /// 不然同一個 refresh token 會被用兩次，第二次可能被拒絕
    private var refreshing: Task<ChatGPTTokens, any Error>?

    /// 剩不到這麼久就先換新，免得請求送到一半過期
    static let refreshMargin: TimeInterval = 300

    public init(
        path: String, loginCommand: String, auth: ChatGPTAuth = ChatGPTAuth(),
        now: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.path = path
        self.loginCommand = loginCommand
        self.auth = auth
        self.now = now
    }

    /// 目前可以用的 token。
    /// - Parameter forceRefresh: true 代表剛被拒絕（401）。先看檔案是不是被重新登入換掉了，
    ///   換掉了就用新的；沒換才用 refresh token 換新
    /// - Returns: 還沒過期的 token
    /// - Throws: ``RuntimeError`` 如果還沒登入，或登入已經失效（訊息裡有要打的指令）
    public func tokens(forceRefresh: Bool = false) async throws -> ChatGPTTokens {
        var tokens: ChatGPTTokens
        var mustRefresh = false
        if forceRefresh {
            let saved = try Self.load(from: path)
            if let saved, saved != cached {
                tokens = saved
            } else if let current = cached ?? saved {
                tokens = current
                mustRefresh = true
            } else {
                throw notLoggedIn
            }
        } else if let cached {
            tokens = cached
        } else if let saved = try Self.load(from: path) {
            tokens = saved
        } else {
            throw notLoggedIn
        }
        if mustRefresh || tokens.expiresAt.timeIntervalSince(now()) < Self.refreshMargin {
            tokens = try await refreshed(tokens)
        }
        cached = tokens
        return tokens
    }

    func refreshed(_ tokens: ChatGPTTokens) async throws -> ChatGPTTokens {
        if let refreshing { return try await refreshing.value }
        let task = Task { [auth, path, loginCommand] in
            do {
                let fresh = try await auth.refresh(tokens.refreshToken)
                try Self.save(fresh, to: path)
                return fresh
            } catch let error as ChatGPTAuthError {
                throw RuntimeError.message("\(error.message)\n重新登入：\(loginCommand)")
            }
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    var notLoggedIn: RuntimeError {
        RuntimeError.message("還沒用 ChatGPT 帳號登入。先在終端機執行：\(loginCommand)")
    }

    // MARK: - 檔案

    /// 讀 token 檔。檔案不存在回 nil，存在卻解不開就報錯（不要當成沒登入，免得蓋掉）
    public static func load(from path: String) throws -> ChatGPTTokens? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        do {
            return try decoder.decode(ChatGPTTokens.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        } catch {
            throw RuntimeError.message("ChatGPT 的 token 檔解不開（\(path)）：\(error)。刪掉它再重新登入。")
        }
    }

    /// 寫 token 檔：先寫暫存檔、設好權限（只有自己能讀寫）再改名，
    /// 寫到一半當掉也不會留下半個檔案，權限也不會有一瞬間是別人讀得到的
    public static func save(_ tokens: ChatGPTTokens, to path: String) throws {
        let temporary = path + ".tmp"
        let created = FileManager.default.createFile(
            atPath: temporary, contents: try encoder.encode(tokens), attributes: [.posixPermissions: 0o600])
        guard created else { throw RuntimeError.message("寫不進 token 檔：\(temporary)") }
        if FileManager.default.fileExists(atPath: path) {
            _ = try FileManager.default.replaceItemAt(
                URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: temporary))
        } else {
            try FileManager.default.moveItem(atPath: temporary, toPath: path)
        }
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
