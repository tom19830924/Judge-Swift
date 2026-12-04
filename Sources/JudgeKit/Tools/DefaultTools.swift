import Foundation
import Foundry

/// 代理人預設帶的工具組：夠它讀寫檔案、跑指令，自己開發自己。
public enum DefaultTools {
    /// - Parameters:
    ///   - workdir: 相對路徑和指令的起點
    ///   - secretKeys: 不傳給子程序的環境變數（API key、bot token 等）
    ///   - registry: 正在執行的指令名冊，中斷整個程式時用得到
    /// - Returns: 五個工具：讀檔、寫檔、改檔、跑指令、問用戶
    public static func all(
        workdir: String, secretKeys: some Sequence<String>,
        registry: ShellProcessRegistry = ShellProcessRegistry(),
    ) -> [any Tool] {
        [
            ReadFileTool(workdir: workdir),
            WriteFileTool(workdir: workdir),
            EditFileTool(workdir: workdir),
            RunCommandTool(workdir: workdir, secretKeys: secretKeys, registry: registry),
            AskTool(),
        ]
    }
}
