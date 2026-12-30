import Foundation

struct HLSVariant: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let bandwidth: Int
    let resolution: String?

    var height: Int? {
        guard let r = resolution?.lowercased() else { return nil }
        let parts = r.split(separator: "x")
        guard parts.count == 2, let h = Int(parts[1]) else { return nil }
        return h
    }

    var shortLabel: String {
        if let h = height { return "\(h)p" }
        let mbps = Double(bandwidth) / 1_000_000.0
        return String(format: "%.1f Mbps", mbps)
    }

    var detailLabel: String {
        let mbps = Double(bandwidth) / 1_000_000.0
        let rateStr = mbps >= 1.0
            ? String(format: "%.1f Mbps", mbps)
            : "\(max(1, bandwidth / 1000)) kbps"
        if let h = height {
            return "\(h)p · \(rateStr)"
        }
        if let r = resolution, !r.isEmpty {
            return "\(r) · \(rateStr)"
        }
        return rateStr
    }
}

struct HLSPlan {
    var segments: [URL]
    var initSegment: URL?
    var fmp4: Bool        // true when the stream can be saved directly as one MP4 file
    var encrypted: Bool
    var selectedBandwidth: Int?
}

enum HLSError: Error { case bad }

/// Reads an HLS playlist and, for simple fragmented-MP4 streams, downloads and joins the pieces
/// into a single .mp4 file. Other streams (MPEG-TS, encrypted, separate audio) use the system downloader.
enum HLSFetcher {
    static func request(_ url: URL, _ headers: [String: String]) -> URLRequest {
        var r = URLRequest(url: url)
        r.allowsCellularAccess = !UserDefaults.standard.bool(forKey: "wifiOnly")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    static func fetchData(_ url: URL, _ headers: [String: String]) async throws -> Data {
        let (d, resp) = try await URLSession.shared.data(for: request(url, headers))
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw HLSError.bad }
        return d
    }

    static func attribute(_ line: String, _ key: String) -> String? {
        let needle = key + "="
        var searchStart = line.startIndex
        while let r = line.range(of: needle, range: searchStart..<line.endIndex) {
            if r.lowerBound == line.startIndex {
                return extractValue(from: line[r.upperBound...])
            }
            let prev = line[line.index(before: r.lowerBound)]
            if prev == "," || prev == ":" || prev == " " || prev == "\t" {
                return extractValue(from: line[r.upperBound...])
            }
            searchStart = r.upperBound
        }
        return nil
    }

    private static func extractValue(from raw: Substring) -> String {
        var rest = raw
        if rest.hasPrefix("\"") {
            rest = rest.dropFirst()
            return String(rest.prefix(while: { $0 != "\"" }))
        }
        return String(rest.prefix(while: { $0 != "," }))
    }

    private static func parseVariants(from text: String, baseURL: URL) -> [HLSVariant] {
        guard text.contains("#EXT-X-STREAM-INF") else { return [] }
        let lines = text.components(separatedBy: .newlines)
        var list: [HLSVariant] = []
        var seenHeights = Set<String>()
        var i = 0
        while i < lines.count {
            let l = lines[i].trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("#EXT-X-STREAM-INF") {
                let bw = Int(attribute(l, "BANDWIDTH") ?? "") ?? 0
                let res = attribute(l, "RESOLUTION")
                var j = i + 1
                while j < lines.count,
                      lines[j].trimmingCharacters(in: .whitespaces).isEmpty || lines[j].hasPrefix("#") {
                    j += 1
                }
                if j < lines.count {
                    let target = lines[j].trimmingCharacters(in: .whitespaces)
                    if let u = URL(string: target, relativeTo: baseURL)?.absoluteURL, bw > 0 {
                        let dedupKey = "\(res ?? "")|\(bw / 50_000)"
                        if !seenHeights.contains(dedupKey) {
                            seenHeights.insert(dedupKey)
                            list.append(HLSVariant(url: u, bandwidth: bw, resolution: res))
                        }
                    }
                }
                i = j
            }
            i += 1
        }
        return list.sorted { $0.bandwidth > $1.bandwidth }
    }

    /// Inspects a master playlist and returns selectable quality variants (descending by bitrate).
    static func variants(url: URL, headers: [String: String]) async -> [HLSVariant] {
        guard let data = try? await fetchData(url, headers) else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        return parseVariants(from: text, baseURL: url)
    }

    static func plan(url: URL, headers: [String: String], preferredBandwidth: Int? = nil) async throws -> HLSPlan {
        var text = String(decoding: try await fetchData(url, headers), as: UTF8.self)
        var base = url
        var forcePackage = false
        var chosenBW: Int?
        if text.contains("#EXT-X-STREAM-INF") {
            if (text.contains("TYPE=AUDIO") || text.contains("TYPE=SUBTITLES")) && text.contains("URI=") {
                forcePackage = true
            }
            let parsed = parseVariants(from: text, baseURL: url)
            let chosen: HLSVariant?
            if let pref = preferredBandwidth {
                chosen = parsed.min(by: { abs($0.bandwidth - pref) < abs($1.bandwidth - pref) })
            } else {
                chosen = parsed.first
            }
            guard let pick = chosen else { throw HLSError.bad }
            chosenBW = pick.bandwidth
            base = pick.url
            text = String(decoding: try await fetchData(pick.url, headers), as: UTF8.self)
        }
        var segs: [URL] = []
        var initSeg: URL?
        var mapCount = 0
        var hasDiscontinuity = false
        var encrypted = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-MAP") {
                mapCount += 1
                if let u = attribute(line, "URI") { initSeg = URL(string: u, relativeTo: base)?.absoluteURL }
            } else if line.hasPrefix("#EXT-X-DISCONTINUITY") && !line.hasPrefix("#EXT-X-DISCONTINUITY-SEQUENCE") {
                hasDiscontinuity = true
            } else if line.hasPrefix("#EXT-X-KEY") {
                if let m = attribute(line, "METHOD"), m != "NONE" { encrypted = true }
            } else if !line.hasPrefix("#"), let u = URL(string: line, relativeTo: base)?.absoluteURL {
                segs.append(u)
            }
        }
        guard !segs.isEmpty else { throw HLSError.bad }
        let vod = text.contains("#EXT-X-ENDLIST")
        let ranges = text.contains("#EXT-X-BYTERANGE")
        return HLSPlan(segments: segs, initSegment: initSeg,
                       fmp4: initSeg != nil && mapCount == 1 && !hasDiscontinuity && vod && !ranges && !forcePackage,
                       encrypted: encrypted,
                       selectedBandwidth: chosenBW)
    }

    static func download(plan: HLSPlan, headers: [String: String], to file: URL,
                         progress: @escaping (Double) -> Void) async throws {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let fh = try FileHandle(forWritingTo: file)
        defer { try? fh.close() }
        var parts: [URL] = []
        if let i = plan.initSegment { parts.append(i) }
        parts += plan.segments
        for (n, u) in parts.enumerated() {
            try Task.checkCancellation()
            let data = try await fetchData(u, headers)
            try fh.write(contentsOf: data)
            progress(Double(n + 1) / Double(parts.count))
        }
    }
}
