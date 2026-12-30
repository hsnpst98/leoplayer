import Foundation

struct Cue {
    let start: Double
    let end: Double
    let text: String
}

enum SubtitleParser {
    static func parse(data: Data) -> [Cue] {
        let raw = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1254)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
        return parse(raw)
    }

    /// Reads .srt and .vtt files.
    static func parse(_ raw: String) -> [Cue] {
        var text = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        text = text.replacingOccurrences(of: "\n[ \\t]+\n", with: "\n\n", options: .regularExpression)
        var cues: [Cue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n").filter { !$0.isEmpty }
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count >= 2 else { continue }
            let endStr = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
            guard let s = time(parts[0]), let e = time(endStr) else { continue }
            var body = lines[(ti + 1)...].joined(separator: "\n")
            body = body.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            body = body.replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
            if body.isEmpty { continue }
            cues.append(Cue(start: s, end: e, text: body))
        }
        return cues.sorted { $0.start < $1.start }
    }

    static func time(_ str: String) -> Double? {
        let t = str.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let p = t.split(separator: ":").map(String.init)
        guard p.count == 2 || p.count == 3 else { return nil }
        var total = 0.0
        for comp in p {
            guard let v = Double(comp) else { return nil }
            total = total * 60 + v
        }
        return total
    }
}
