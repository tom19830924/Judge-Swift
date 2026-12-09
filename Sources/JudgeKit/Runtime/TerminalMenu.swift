import Foundation

/// 在終端機讓用戶從清單裡挑一個。
///
/// 真正的終端機（Terminal.app、iTerm）用上下鍵移動、Enter 確定；
/// 不支援的環境（例如 Xcode 的主控台，不吃方向鍵也畫不出游標移動）退回成輸入編號或名稱。
enum TerminalMenu {
    /// 挑一個選項，回傳選到的那個
    /// - Throws: ``RuntimeError`` 如果用戶取消（Ctrl+C），或輸入已經結束（沒有人可以回答）
    static func choose(title: String, options: [String]) throws -> String {
        if supportsArrowKeys {
            return try arrowMenu(title: title, options: options)
        }
        return try numberedMenu(title: title, options: options)
    }

    /// 輸入輸出都接著終端機，而且終端機懂游標控制碼，才能用上下鍵選單
    static var supportsArrowKeys: Bool {
        let term = ProcessInfo.processInfo.environment["TERM"] ?? ""
        return isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0 && !term.isEmpty && term != "dumb"
    }

    // MARK: - 上下鍵選單

    enum Key: Equatable {
        case up, down, enter, cancel
    }

    /// 按鍵送進來的位元組。方向鍵是 ESC [ A／B（有些終端機送 ESC O A／B）
    static func key(from bytes: [UInt8]) -> Key? {
        switch bytes {
        case [0x1B, 0x5B, 0x41], [0x1B, 0x4F, 0x41]: return .up
        case [0x1B, 0x5B, 0x42], [0x1B, 0x4F, 0x42]: return .down
        case [0x0D], [0x0A]: return .enter
        case [0x03]: return .cancel  // Ctrl+C
        default: return nil
        }
    }

    /// 選單的狀態，跟終端機無關，好測
    struct State {
        let options: [String]
        var selected = 0

        enum Outcome: Equatable {
            case chosen(String)
            case cancelled
        }

        /// 處理一個按鍵。回傳 nil 表示還沒選完，要重畫再等下一個鍵。上下移動到頭會繞回另一端
        mutating func handle(_ key: Key) -> Outcome? {
            switch key {
            case .up: selected = (selected - 1 + options.count) % options.count
            case .down: selected = (selected + 1) % options.count
            case .enter: return .chosen(options[selected])
            case .cancel: return .cancelled
            }
            return nil
        }

        /// 每個選項一行，選中的那行前面有箭頭
        var lines: [String] {
            options.enumerated().map { index, option in
                index == selected ? "❯ \(option)" : "  \(option)"
            }
        }
    }

    static func arrowMenu(title: String, options: [String]) throws -> String {
        var original = termios()
        guard tcgetattr(STDIN_FILENO, &original) == 0 else {
            return try numberedMenu(title: title, options: options)
        }
        // 關掉整行輸入（一個鍵就讀一次）、回顯，還有 Ctrl+C 的訊號：
        // 讓 Ctrl+C 變成一般的按鍵自己處理，終端機才一定會被還原，不會留在不回顯的狀態
        var raw = original
        raw.c_lflag &= ~tcflag_t(ICANON | ECHO | ISIG)
        withUnsafeMutableBytes(of: &raw.c_cc) { cc in
            cc[Int(VMIN)] = 1
            cc[Int(VTIME)] = 0
        }
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        defer {
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &original)
            write("\u{1B}[?25h")  // 游標顯示回來
        }

        var state = State(options: options)
        write("\(title)\n\u{1B}[?25l")  // 選單期間藏起游標
        draw(state.lines, redraw: false)
        while true {
            var buffer = [UInt8](repeating: 0, count: 8)
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            guard count > 0 else { throw RuntimeError.message("沒有選擇代理人，結束。") }
            guard let key = key(from: Array(buffer[0..<count])) else { continue }
            switch state.handle(key) {
            case .chosen(let option): return option
            case .cancelled: throw RuntimeError.message("已取消。")
            case nil: draw(state.lines, redraw: true)
            }
        }
    }

    /// 畫出選項。重畫時先把游標移回第一行，每行清掉再寫
    static func draw(_ lines: [String], redraw: Bool) {
        var output = redraw ? "\u{1B}[\(lines.count)A" : ""
        for line in lines { output += "\r\u{1B}[2K\(line)\n" }
        write(output)
    }

    static func write(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    // MARK: - 輸入編號

    /// 列出編號，讓用戶輸入編號或名稱。打錯就再問一次；輸入結束（沒有人可以回答）就報錯，不會卡住
    static func numberedMenu(
        title: String, options: [String],
        input: () -> String? = { readLine() },
        output: (String) -> Void = { print($0) },
    ) throws -> String {
        output(title)
        for (index, option) in options.enumerated() { output("  \(index + 1)) \(option)") }
        while true {
            output("輸入編號或名稱：")
            guard let answer = input()?.trimmingCharacters(in: .whitespaces) else {
                throw RuntimeError.message("沒有選擇代理人，結束。")
            }
            if let number = Int(answer), options.indices.contains(number - 1) { return options[number - 1] }
            if options.contains(answer) { return answer }
            output("請輸入 1 到 \(options.count) 的編號，或代理人的名稱。")
        }
    }
}
