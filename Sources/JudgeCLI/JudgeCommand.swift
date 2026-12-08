import Foundation
import Foundry
import JudgeKit

/// 指令進入點。邏輯都在 JudgeKit，這裡只負責收參數和把錯誤印給用戶。
@main
struct JudgeCommand {
    static func main() async {
        do {
            try await Runtime.main(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data((error.readableMessage + "\n").utf8))
            exit(1)
        }
    }
}
