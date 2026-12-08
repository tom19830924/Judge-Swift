import Foundation
import Foundry
import HTTPKit

/// 用 ChatGPT 帳號（月費訂閱）登入，拿到呼叫 Codex 端點用的 token。
///
/// 走的是 OpenAI 給 Codex CLI 用的 OAuth：client id 和端點都跟 Codex CLI 一樣
/// （pi、Hermes 也是沿用這組）。這不是公開的 API，OpenAI 隨時可能改。
///
/// 登入用裝置碼：程式要一組代碼，用戶到網頁上輸入並登入，程式在背景等它完成。
/// 不需要在本機開網頁伺服器接回呼，在任何地方都能登入。
public struct ChatGPTAuth: Sendable {
    public static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    public static let authBaseURL = "https://auth.openai.com"
    /// 用戶要打開這個網址輸入代碼
    public static let verificationURL = "\(authBaseURL)/codex/device"
    /// 裝置碼最多等這麼久，超過就要重新開始
    public static let deviceCodeTimeout = Duration.seconds(15 * 60)

    let client: JSONClient
    /// 等待的方式。測試換成不真的睡，免得一個測試跑好幾秒
    let sleep: @Sendable (Duration) async throws -> Void
    let now: @Sendable () -> Date

    public init(
        transport: any HTTPTransport = URLSessionTransport(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = Date.init,
    ) {
        // 登入是互動的，失敗就直接報，不要背著用戶重試好幾次
        self.client = JSONClient(transport: transport, retry: .none)
        self.sleep = sleep
        self.now = now
    }

    // MARK: - 裝置碼

    /// 要一組代碼。拿到之後請用戶打開 ``verificationURL`` 輸入 `userCode`。
    public func requestDeviceCode() async throws -> ChatGPTDeviceCode {
        let response: DeviceCodeResponse = try await client.send(
            try jsonRequest("/api/accounts/deviceauth/usercode", ["client_id": .string(Self.clientID)]))
        let interval =
            response.interval.flatMap(\.intValue) ?? response.interval?.stringValue.flatMap { Int($0) }
        return ChatGPTDeviceCode(
            deviceAuthID: response.deviceAuthID, userCode: response.userCode,
            interval: .seconds(interval ?? 5))
    }

    /// 等用戶在網頁上登入完成，換成 token。
    /// - Throws: ``ChatGPTAuthError`` 如果逾時或被拒絕；被取消時丟 `CancellationError`
    public func waitForLogin(_ code: ChatGPTDeviceCode) async throws -> ChatGPTTokens {
        let deadline = now().addingTimeInterval(Double(Self.deviceCodeTimeout.components.seconds))
        var interval = code.interval
        while now() < deadline {
            try await sleep(interval)
            do {
                let granted: DeviceTokenResponse = try await client.send(
                    try jsonRequest(
                        "/api/accounts/deviceauth/token",
                        ["device_auth_id": .string(code.deviceAuthID), "user_code": .string(code.userCode)]))
                return try await exchange(code: granted.authorizationCode, verifier: granted.codeVerifier)
            } catch HTTPError.status(let status, let body) {
                switch Self.pollState(status: status, body: body) {
                case .pending: continue
                case .slowDown: interval += .seconds(5)
                case .failed: throw ChatGPTAuthError.loginFailed(detail: body)
                }
            }
        }
        throw ChatGPTAuthError.timedOut
    }

    enum PollState { case pending, slowDown, failed }

    /// 還沒登入時回 403 或 404（pi 的實作就是這樣認的），或明確的 pending 錯誤碼
    static func pollState(status: Int, body: String) -> PollState {
        if status == 403 || status == 404 || body.contains("deviceauth_authorization_pending") {
            return .pending
        }
        if body.contains("slow_down") { return .slowDown }
        return .failed
    }

    // MARK: - token

    /// 裝置碼登入完成後，用拿到的授權碼換 token
    func exchange(code: String, verifier: String) async throws -> ChatGPTTokens {
        try await token([
            "grant_type": "authorization_code", "client_id": Self.clientID, "code": code,
            "code_verifier": verifier, "redirect_uri": "\(Self.authBaseURL)/deviceauth/callback",
        ])
    }

    /// 用 refresh token 換新的 token。**每次都會拿到新的 refresh token，一定要存回去**，
    /// 舊的可能就不能再用了。
    /// - Throws: ``ChatGPTAuthError/refreshRejected(detail:)`` 如果 refresh token 已經失效，要重新登入
    public func refresh(_ refreshToken: String) async throws -> ChatGPTTokens {
        do {
            return try await token([
                "grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": Self.clientID,
            ])
        } catch HTTPError.status(let status, let body) where (400..<500).contains(status) {
            throw ChatGPTAuthError.refreshRejected(detail: body)
        }
    }

    func token(_ form: KeyValuePairs<String, String>) async throws -> ChatGPTTokens {
        guard let url = URL(string: "\(Self.authBaseURL)/oauth/token") else {
            throw HTTPError.transport(message: "網址組不出來")
        }
        let body = form.map { "\(Self.formEncoded($0.key))=\(Self.formEncoded($0.value))" }.joined(
            separator: "&")
        let request = HTTPRequest(
            method: "POST", url: url, headers: ["content-type": "application/x-www-form-urlencoded"],
            body: Data(body.utf8))
        let response: TokenResponse = try await client.send(request)
        guard let accountID = Self.accountID(from: response.accessToken) else {
            throw ChatGPTAuthError.missingAccountID
        }
        return ChatGPTTokens(
            accessToken: response.accessToken, refreshToken: response.refreshToken,
            expiresAt: now().addingTimeInterval(Double(response.expiresIn)), accountID: accountID)
    }

    /// 表單的值只留英數字和 `-._~`，其他全部編碼。
    /// 不能用 URLComponents：它不編碼 `+`，表單會把 `+` 當成空白，token 就壞了
    static func formEncoded(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics.intersection(.init(charactersIn: "\u{0}"..."\u{7F}"))
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// 帳號 id 在 access token（JWT）的 `https://api.openai.com/auth` 欄位裡，每次請求都要帶
    static func accountID(from accessToken: String) -> String? {
        let parts = accessToken.split(separator: ".")
        guard parts.count == 3 else { return nil }
        // JWT 用的是 base64url 而且不補等號
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(
            of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
            let claims = try? JSONDecoder().decode(JSONValue.self, from: data),
            let id = claims["https://api.openai.com/auth"]?["chatgpt_account_id"]?.stringValue, !id.isEmpty
        else { return nil }
        return id
    }

    func jsonRequest(_ path: String, _ body: [String: JSONValue]) throws -> HTTPRequest {
        guard let url = URL(string: Self.authBaseURL + path) else {
            throw HTTPError.transport(message: "網址組不出來")
        }
        return HTTPRequest(
            method: "POST", url: url, headers: ["content-type": "application/json"],
            body: try JSONClient.jsonBody(body))
    }

    struct DeviceCodeResponse: Decodable {
        var deviceAuthID: String
        var userCode: String
        /// 有時是數字、有時是字串
        var interval: JSONValue?

        enum CodingKeys: String, CodingKey {
            case deviceAuthID = "device_auth_id"
            case userCode = "user_code"
            case interval
        }
    }

    struct DeviceTokenResponse: Decodable {
        var authorizationCode: String
        var codeVerifier: String

        enum CodingKeys: String, CodingKey {
            case authorizationCode = "authorization_code"
            case codeVerifier = "code_verifier"
        }
    }

    struct TokenResponse: Decodable {
        var accessToken: String
        var refreshToken: String
        var expiresIn: Int

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
        }
    }
}

/// 一組裝置碼
public struct ChatGPTDeviceCode: Sendable, Hashable {
    public var deviceAuthID: String
    /// 給用戶在網頁上輸入的代碼
    public var userCode: String
    /// 隔多久問一次登入好了沒
    public var interval: Duration
}

/// 登入拿到的 token。access token 會過期，過期前用 refresh token 換新的。
public struct ChatGPTTokens: Codable, Sendable, Hashable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date
    /// 每次請求都要帶的帳號 id
    public var accountID: String

    public init(accessToken: String, refreshToken: String, expiresAt: Date, accountID: String) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.accountID = accountID
    }
}

public enum ChatGPTAuthError: DescribedError {
    case timedOut
    case loginFailed(detail: String)
    case missingAccountID
    /// refresh token 失效了（例如在別的地方登出），只能重新登入
    case refreshRejected(detail: String)

    public var message: String {
        switch self {
        case .timedOut: return "等太久了，登入沒有完成。重新執行一次登入。"
        case .loginFailed(let detail): return "ChatGPT 登入失敗：\(detail)"
        case .missingAccountID: return "ChatGPT 登入回來的 token 裡沒有帳號 id，可能 OpenAI 改了格式。"
        case .refreshRejected(let detail): return "ChatGPT 的登入已經失效，要重新登入：\(detail)"
        }
    }
}
