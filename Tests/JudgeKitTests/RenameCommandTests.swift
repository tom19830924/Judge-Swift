import Foundation
import Foundry
import TestSupport
import Testing

@testable import JudgeKit

@Suite("/rename")
struct RenameCommandTests {
    func makeAgent(model: FakeModel, channel: FakeChannel, store: SessionStore) -> Agent {
        Agent(model: model, channel: channel, store: store, logger: .silent) { "系統提示" }
    }

    func send(_ agent: Agent, _ text: String) async {
        await agent.handleMessage(IncomingMessage.typed(chatID: "1", text: text))
        await agent.drain()
    }

    @Test("/rename 帶名稱時直接寫進資料庫，不呼叫模型")
    func renameWithArgument() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [.text("你好")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "幫我看一下程式")
        await send(agent, "/rename  重構  計畫 ")

        #expect(await model.requests.count == 1)
        #expect(await channel.sentTexts.last == "已命名為：重構 計畫")
        let recent = try await store.recentSessions(chatID: "1", limit: 10)
        #expect(recent[0].title == "重構 計畫")
    }

    @Test("/rename 不帶名稱時請模型取，問答不進對話紀錄")
    func renameAsksModel() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [.text("你好"), .text("「重構計畫」。")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "幫我看一下程式")
        await send(agent, "/rename")

        // 取名那次是獨立請求：不帶工具、也不帶原本的對話
        let titleRequest = await model.requests[1]
        #expect(titleRequest.tools.isEmpty)
        #expect(titleRequest.messages.count == 1)
        #expect(titleRequest.messages[0].text.contains("用戶：幫我看一下程式"))

        #expect(await channel.sentTexts.last == "已命名為：重構計畫")
        let recent = try await store.recentSessions(chatID: "1", limit: 10)
        #expect(recent[0].title == "重構計畫")
        // 問答沒有寫進紀錄，下一輪推論看不到它
        #expect(try await store.messages(of: recent[0].id).untagged == [.user("幫我看一下程式"), .assistant("你好")])
    }

    @Test("/rename 之後的推論不會帶到取名的問答")
    func renameKeepsContextClean() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [.text("你好"), .text("重構計畫"), .text("好")])
        let agent = makeAgent(model: model, channel: FakeChannel(), store: store)
        await send(agent, "甲")
        await send(agent, "/rename")
        await send(agent, "乙")

        #expect(await model.requests[2].messages.untagged == [.user("甲"), .assistant("你好"), .user("乙")])
    }

    @Test("還沒有對話內容時 /rename 不呼叫模型")
    func renameWithoutSession() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "/rename")

        #expect(await model.requests.isEmpty)
        #expect(await channel.sentTexts == ["目前沒有對話內容，無法命名。"])
    }

    @Test("模型沒給出名稱時提示用戶自己指定，標題不變")
    func renameWithEmptyModelReply() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [.text("你好"), .text("「」")])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "幫我看一下程式")
        await send(agent, "/rename")

        #expect(await channel.sentTexts.last?.contains("模型沒有給出名稱") == true)
        let recent = try await store.recentSessions(chatID: "1", limit: 10)
        #expect(recent[0].title == "幫我看一下程式")
    }

    @Test("取名的請求失敗時講出原因，標題不變")
    func renameReportsModelError() async throws {
        let store = try await SessionStore(path: ":memory:")
        let model = FakeModel(replies: [.text("你好"), .failure(RuntimeError.message("炸了"))])
        let channel = FakeChannel()
        let agent = makeAgent(model: model, channel: channel, store: store)
        await send(agent, "幫我看一下程式")
        await send(agent, "/rename")

        #expect(await channel.sentTexts.last?.contains("炸了") == true)
        let recent = try await store.recentSessions(chatID: "1", limit: 10)
        #expect(recent[0].title == "幫我看一下程式")
    }
}
