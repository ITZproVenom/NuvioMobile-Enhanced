import Foundation

struct NativeSubtitleCue: Equatable {
    let start: Double
    let end: Double
    let text: String
}

enum NativeSubtitleParser {
    // SRT and text WebVTT. Deliberately no HTML renderer or script execution.
    static func parse(_ input: String) -> [NativeSubtitleCue] {
        let normalized = input.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var cues: [NativeSubtitleCue] = []
        var i = 0
        while i < lines.count && cues.count < 50_000 {
            let line = lines[i]
            i += 1
            let parts = line.components(separatedBy: "-->")
            guard parts.count == 2, let start = timestamp(parts[0]), let end = timestamp(parts[1]), end > start else { continue }
            var body: [String] = []
            while i < lines.count {
                let next = lines[i].trimmingCharacters(in: .whitespaces)
                if next.isEmpty { i += 1; break }
                if next.contains("-->") { break }
                body.append(next)
                i += 1
            }
            let text = body.joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: " ")
            if !text.isEmpty { cues.append(NativeSubtitleCue(start: start, end: end, text: String(text.prefix(2000)))) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    static func timestamp(_ raw: String) -> Double? {
        guard let value = raw.split(whereSeparator: \.isWhitespace).first else { return nil }
        let pieces = value.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(pieces.count), let seconds = Double(pieces.last!), seconds.isFinite,
              seconds >= 0, seconds < 60, let minutes = Int(pieces[pieces.count - 2]), minutes >= 0, minutes < 60 else { return nil }
        let hours = pieces.count == 3 ? Int(pieces[0]) : 0
        guard let hours, (0...999).contains(hours) else { return nil }
        return Double(hours * 3600 + minutes * 60) + seconds
    }

    static func caption(at position: Double, cues: [NativeSubtitleCue]) -> String {
        guard position.isFinite else { return "" }
        // Search only cues whose start is not in the future; overlapping cues are supported.
        var low = 0, high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].start <= position { low = mid + 1 } else { high = mid }
        }
        return cues[..<low].filter { position < $0.end }.map(\.text).joined(separator: "\n")
    }
}
