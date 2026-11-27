import Foundation
import JudgeRuntime

@main
struct JudgeCommand {
    static func main() async {
        do {
            try await Runtime.run(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
