import Foundation

/// 一条外部字幕条目（秒）。
struct SubtitleCue {
    let start: Double
    let end: Double
    let text: String
}

/// 外部字幕解析与查找：支持 SRT / WebVTT。
/// - 编码回退：UTF-8（含 BOM）→ UTF-16 → GB18030（常见中文旧字幕）→ Latin-1，绝不因编码问题崩溃。
/// - 解析失败返回空数组，由调用方提示用户。
enum SubtitleManager {
    static let supportedExtensions: Set<String> = ["srt", "vtt"]

    // MARK: - 解析入口

    static func parse(fileURL url: URL) -> [SubtitleCue] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return parse(text: decode(data))
    }

    // MARK: - 查找当前时间应显示的字幕

    /// cues 需按 start 升序（parse 已保证）。二分定位后仅检查相邻一条，覆盖双行/轻微重叠字幕。
    static func text(at time: Double, in cues: [SubtitleCue]) -> String? {
        guard !cues.isEmpty, time >= 0 else { return nil }
        var low = 0
        var high = cues.count - 1
        var index = -1
        while low <= high {
            let mid = (low + high) >> 1
            if cues[mid].start <= time {
                index = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        guard index >= 0 else { return nil }
        if time <= cues[index].end { return cues[index].text }
        let next = index + 1
        if next < cues.count, cues[next].start <= time, time <= cues[next].end {
            return cues[next].text
        }
        return nil
    }

    // MARK: - 编码回退解码

    static func decode(_ data: Data) -> String {
        // UTF-8 BOM
        if data.count >= 3, data[0] == 0xEF, data[1] == 0xBB, data[2] == 0xBF,
           let utf8 = String(data: data.dropFirst(3), encoding: .utf8) {
            return utf8
        }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        // UTF-16（String 会依据 BOM 自动判断字节序）
        if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        // GB 系中文旧字幕：NSStringEncoding 与 CF 编码注册表同值（0x0694 GB18030 / 0x0693 GBK / 0x0692 GB2312）。
        // 平台不支持时 String(data:encoding:) 返回 nil，自然落到下一个回退分支。
        for rawValue: UInt in [0x0694, 0x0693, 0x0692] {
            if let gbk = String(data: data, encoding: String.Encoding(rawValue: rawValue)) { return gbk }
        }
        // 兜底：有损 UTF-8，保证有内容可解析
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - SRT / WebVTT 文本解析

    static func parse(text raw: String) -> [SubtitleCue] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if let first = lines.first, first.hasPrefix("\u{FEFF}") {
            lines[0].removeFirst()
        }

        var cues: [SubtitleCue] = []
        var index = 0
        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if let (start, end) = timestampLine(line) {
                index += 1
                var textLines: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.isEmpty || timestampLine(candidate) != nil { break }
                    // 跳过纯数字行（SRT 序号偶尔与时间轴之间没有空行）
                    if Int(candidate) != nil, !textLines.isEmpty || isLikelyIndex(lines, index) {
                        index += 1
                        continue
                    }
                    textLines.append(candidate)
                    index += 1
                }
                let cleaned = cleanText(textLines)
                if !cleaned.isEmpty, end > start {
                    cues.append(SubtitleCue(start: start, end: end, text: cleaned))
                }
            } else {
                index += 1
            }
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// 判断一行是否为时间轴行；返回起止秒。
    /// 兼容 `00:01:02,345 --> 00:01:05,000`（SRT）与 `00:01:02.345 --> 00:01:05.000 line:90%`（VTT，忽略位置设置）。
    private static func timestampLine(_ line: String) -> (Double, Double)? {
        guard line.contains("-->") else { return nil }
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2 else { return nil }
        let left = parts[0].trimmingCharacters(in: .whitespaces)
        // 右侧可能带 VTT 位置设置，只取第一个空白分隔的 token
        let right = parts[1].trimmingCharacters(in: .whitespaces)
            .split(separator: " ").first.map(String.init) ?? ""
        guard let start = parseTime(left), let end = parseTime(right) else { return nil }
        return (start, end)
    }

    private static func parseTime(_ value: String) -> Double? {
        let parts = value.split(separator: ":").map(String.init)
        var hours = 0.0
        var minutes = 0.0
        var secondsPart = ""
        switch parts.count {
        case 2:
            guard let m = Double(parts[0]) else { return nil }
            minutes = m
            secondsPart = parts[1]
        case 3:
            guard let h = Double(parts[0]), let m = Double(parts[1]) else { return nil }
            hours = h
            minutes = m
            secondsPart = parts[2]
        default:
            return nil
        }
        let split = secondsPart.split(whereSeparator: { $0 == "." || $0 == "," }).map(String.init)
        guard let seconds = Double(split[0]) else { return nil }
        var fraction = 0.0
        if split.count >= 2, let frac = Double("0." + split[1]) {
            fraction = frac
        }
        let total = hours * 3600 + minutes * 60 + seconds + fraction
        return total.isFinite ? total : nil
    }

    /// 纯数字行是否更像 SRT 序号（下一行是时间轴）而不是字幕正文。
    private static func isLikelyIndex(_ lines: [String], _ index: Int) -> Bool {
        let next = index + 1
        guard next < lines.count else { return false }
        return timestampLine(lines[next].trimmingCharacters(in: .whitespaces)) != nil
    }

    /// 去掉 HTML / VTT 内联标签与 SRT 换行符 \N，压缩空行。
    private static func cleanText(_ lines: [String]) -> String {
        var result: [String] = []
        for rawLine in lines {
            var line = rawLine
            if line.contains("\\N") {
                line = line.replacingOccurrences(of: "\\N", with: "\n")
            }
            line = line.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            for piece in line.components(separatedBy: "\n") {
                let trimmed = piece.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { result.append(trimmed) }
            }
        }
        return result.joined(separator: "\n")
    }
}
