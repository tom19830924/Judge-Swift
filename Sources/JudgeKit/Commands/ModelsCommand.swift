import Foundation
import Foundry

/// /models：列出現在這家服務商的模型（即時問服務商），選一個後用按鈕問推理設定，
/// 存進 config.json、馬上生效（下一輪就用新的模型）。
///
/// 整個過程在同一則選單訊息裡原地改寫。選單的狀態存在 ``MenuStates``，按鈕按下去由 ``press(_:context:)`` 接手。
struct ModelsCommand: ChatCommand {
    let spec = Command(name: "models", description: "換現在這家服務商的模型")

    /// 這份選單的狀態：問到哪一步，加上那則選單訊息
    struct State: Sendable {
        var flow: ModelsFlow
        var menu: MenuMessage
    }

    func key(_ context: CommandContext) -> String { "models:\(context.chatID)" }

    func run(argument: String, context: CommandContext) async {
        guard let settings = context.settings else {
            await context.reply("這個代理人沒有設定檔，沒辦法換模型。")
            return
        }
        let current = await context.models.current(chatID: context.chatID)
        guard
            let menu = try? await context.channel.sendMenu(
                chatID: context.chatID, text: "正在取得 \(current.provider) 的模型清單…", rows: [])
        else { return }
        do {
            let models = try await settings.listModels(for: try settings.provider(current.provider)).sorted()
            guard !models.isEmpty else {
                await menu.update("\(current.provider) 沒有列出任何模型。", [])
                return
            }
            let flow = ModelsFlow(provider: current.provider, models: models, current: current.model)
            await context.menus.set(key(context), State(flow: flow, menu: menu))
            await menu.update(flow.text, flow.rows)
        } catch {
            await menu.update("取得 \(current.provider) 的模型清單失敗：\(InitFlow.brief(error))", [])
        }
    }

    func press(_ press: MenuPress, context: CommandContext) async {
        // 只認最新那份選單，舊的不理
        guard var state = await context.menus.get(key(context), as: State.self),
            state.menu.id == press.messageID, let outcome = state.flow.handle(press.data)
        else { return }
        switch outcome {
        case .render:
            await context.menus.set(key(context), state)
            await state.menu.update(state.flow.text, state.flow.rows)
        case .finish(let entry):
            await context.menus.set(key(context), nil)
            guard let settings = context.settings else { return }
            do {
                let option = try settings.apply(entry, to: state.flow.provider)
                await context.models.replace(option)
                await state.menu.update(
                    "已換成：\(option.label)（\(ModelsFlow.describe(entry))），下一輪開始生效。", [])
            } catch {
                await state.menu.update("換模型失敗：\(error.readableMessage)", [])
            }
        }
    }
}

/// 選模型的選單：選模型 →（名稱看不出 API 時）選 API → 推理開關（只有 anthropic）→ 推理力度。
///
/// `/models`、`/init`、`/providers` 新增服務商都用它。每一題都有「預設」：不寫進設定檔，交給模型自己決定。
/// 按鈕的 data 以 ``prefix`` 開頭，正常模式靠它找回是哪個指令開的選單。跟通訊軟體無關，好測。
struct ModelsFlow: Sendable, Equatable {
    enum Step: Equatable, Sendable {
        case picking
        case askingAPI(model: String)
        case askingThinking(model: String, api: String)
        case askingEffort(model: String, api: String, thinking: Bool?)
    }

    enum Outcome: Equatable {
        /// 換到下一個畫面（換頁、下一題），要改寫選單
        case render
        /// 都選好了，這是要寫進設定檔的模型
        case finish(Config.ModelEntry)
    }

    static let apis = ["anthropic", "openai", "gemini"]
    static let defaultChoice = "預設"

    /// 每種 API 能填的推理力度。跟各轉接器認得的值一致（見 README）
    static func efforts(for api: String) -> [String] {
        switch api {
        case "anthropic": ["low", "medium", "high", "xhigh", "max"]
        case "openai": ["none", "minimal", "low", "medium", "high", "xhigh"]
        case "gemini": ["minimal", "low", "medium", "high"]
        default: []
        }
    }

    let provider: String
    /// 按鈕 data 的開頭，例如 `models:`
    let prefix: String
    var picker: MenuPicker
    var step = Step.picking

    /// - Parameters:
    ///   - provider: 這是哪家服務商的模型清單
    ///   - models: 服務商列出來的模型
    ///   - current: 現在用的模型，清單上標 ▶；新的服務商還沒有就給 nil
    ///   - prefix: 按鈕 data 的開頭
    init(provider: String, models: [String], current: String?, prefix: String = "models:") {
        self.provider = provider
        self.prefix = prefix
        self.picker = MenuPicker(options: models, prefix: prefix, marked: current)
    }

    /// 處理一次按鈕點擊。不是這一步的按鈕回 nil，什麼都不改
    mutating func handle(_ data: String) -> Outcome? {
        switch step {
        case .picking:
            switch picker.handle(data) {
            case .paged: return .render
            case .chosen(let model):
                guard let api = Config.ModelEntry.guessAPI(for: model) else {
                    step = .askingAPI(model: model)
                    return .render
                }
                return next(model: model, api: api)
            case nil: return nil
            }
        case .askingAPI(let model):
            guard let api = answer(data, "api"), Self.apis.contains(api) else { return nil }
            return next(model: model, api: api)
        case .askingThinking(let model, let api):
            guard let answer = answer(data, "think") else { return nil }
            let thinking: Bool? =
                switch answer {
                case "on": true
                case "off": false
                default: nil
                }
            step = .askingEffort(model: model, api: api, thinking: thinking)
            return .render
        case .askingEffort(let model, let api, let thinking):
            guard let effort = answer(data, "effort") else { return nil }
            var options: Settings = [:]
            if let thinking { options["thinking"] = .bool(thinking) }
            if effort != "default" { options["effort"] = .string(effort) }
            return .finish(Config.ModelEntry(model: model, api: api, options: options))
        }
    }

    /// 選好模型和 API 之後的下一題：anthropic 先問推理開關，其他直接問力度
    mutating func next(model: String, api: String) -> Outcome {
        if api == "anthropic" {
            step = .askingThinking(model: model, api: api)
        } else if !Self.efforts(for: api).isEmpty {
            step = .askingEffort(model: model, api: api, thinking: nil)
        } else {
            return .finish(Config.ModelEntry(model: model, api: api))
        }
        return .render
    }

    /// `models:think:on` 這種按鈕的答案
    func answer(_ data: String, _ question: String) -> String? {
        let head = prefix + question + ":"
        return data.hasPrefix(head) ? String(data.dropFirst(head.count)) : nil
    }

    func button(_ label: String, _ question: String, _ value: String) -> MenuButton {
        MenuButton(label: label, data: prefix + question + ":" + value)
    }

    var text: String {
        let note = "\n「\(Self.defaultChoice)」是不寫進設定檔，交給模型自己決定。"
        switch step {
        case .picking:
            var text = "選擇 \(provider) 要用的模型" + (picker.marked == nil ? "：" : "（▶ 是現在用的）：")
            if picker.pageCount > 1 { text += "\n第 \(picker.page + 1)/\(picker.pageCount) 頁" }
            return text
        case .askingAPI(let model):
            return "「\(model)」從名稱看不出要用哪種 API，請選一個："
        case .askingThinking(let model, _):
            return "\(model)：推理要開嗎？" + note
        case .askingEffort(let model, _, _):
            return "\(model)：推理力度要多少？" + note
        }
    }

    var rows: [[MenuButton]] {
        switch step {
        case .picking:
            return picker.rows
        case .askingAPI:
            return Self.apis.map { [button($0, "api", $0)] }
        case .askingThinking:
            return [
                [
                    button("開", "think", "on"), button("關", "think", "off"),
                    button(Self.defaultChoice, "think", "default"),
                ]
            ]
        case .askingEffort(_, let api, _):
            return Self.efforts(for: api).map { [button($0, "effort", $0)] }
                + [[button(Self.defaultChoice, "effort", "default")]]
        }
    }

    /// 選好的推理設定，給用戶看的一句話
    static func describe(_ entry: Config.ModelEntry) -> String {
        var parts: [String] = []
        if entry.api == "anthropic" {
            let thinking = entry.options["thinking"]?.boolValue.map { $0 ? "開" : "關" } ?? defaultChoice
            parts.append("推理：\(thinking)")
        }
        parts.append("力度：\(entry.options["effort"]?.stringValue ?? defaultChoice)")
        return parts.joined(separator: "，")
    }
}
