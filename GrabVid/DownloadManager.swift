import AVFoundation
import CryptoKit
import Foundation
import Photos
import UIKit

let appUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

// MARK: - Playback progress & Continue Watching store

struct PlaybackInfo {
    let position: Double
    let duration: Double
    let watched: Bool
    let lastPlayed: Date?

    var fraction: Double {
        if watched { return 1.0 }
        guard duration > 0, position > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    var isInProgress: Bool {
        !watched && position > 5 && (duration <= 0 || position < duration - 10)
    }
}

enum PlaybackTracker {
    static func key(for url: URL) -> String {
        if url.isFileURL {
            let full = url.resolvingSymlinksInPath().path
            let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
            if full.hasPrefix(home) {
                return "local:" + String(full.dropFirst(home.count))
            }
            return "local:" + url.lastPathComponent
        }
        return url.absoluteString
    }

    static func info(for url: URL) -> PlaybackInfo {
        let k = key(for: url)
        let ud = UserDefaults.standard
        let pos = (ud.dictionary(forKey: "resumePositions") as? [String: Double])?[k] ?? 0
        let dur = (ud.dictionary(forKey: "videoDurations") as? [String: Double])?[k] ?? 0
        let watched = (ud.dictionary(forKey: "watchedVideos") as? [String: Bool])?[k] ?? false
        let ts = (ud.dictionary(forKey: "videoLastPlayed") as? [String: Double])?[k]
        let date = ts.map { Date(timeIntervalSince1970: $0) }
        return PlaybackInfo(position: pos, duration: dur, watched: watched, lastPlayed: date)
    }

    static func saveProgress(url: URL, current: Double, duration: Double) {
        let k = key(for: url)
        let ud = UserDefaults.standard
        var pos = (ud.dictionary(forKey: "resumePositions") as? [String: Double]) ?? [:]
        var durs = (ud.dictionary(forKey: "videoDurations") as? [String: Double]) ?? [:]
        var watched = (ud.dictionary(forKey: "watchedVideos") as? [String: Bool]) ?? [:]
        var last = (ud.dictionary(forKey: "videoLastPlayed") as? [String: Double]) ?? [:]

        if duration > 0 { durs[k] = duration }
        last[k] = Date().timeIntervalSince1970

        if duration > 15 && current >= duration - max(10, duration * 0.04) {
            pos[k] = nil
            watched[k] = true
        } else if duration > 0, current > 5, current < duration - 10 {
            pos[k] = current
            watched[k] = nil
        } else if current <= 5 {
            pos[k] = nil
        }

        ud.set(pos, forKey: "resumePositions")
        ud.set(durs, forKey: "videoDurations")
        ud.set(watched, forKey: "watchedVideos")
        ud.set(last, forKey: "videoLastPlayed")
    }

    static func markCompleted(url: URL, duration: Double) {
        let k = key(for: url)
        let ud = UserDefaults.standard
        var pos = (ud.dictionary(forKey: "resumePositions") as? [String: Double]) ?? [:]
        var durs = (ud.dictionary(forKey: "videoDurations") as? [String: Double]) ?? [:]
        var watched = (ud.dictionary(forKey: "watchedVideos") as? [String: Bool]) ?? [:]
        var last = (ud.dictionary(forKey: "videoLastPlayed") as? [String: Double]) ?? [:]
        pos[k] = nil
        if duration > 0 { durs[k] = duration }
        watched[k] = true
        last[k] = Date().timeIntervalSince1970
        ud.set(pos, forKey: "resumePositions")
        ud.set(durs, forKey: "videoDurations")
        ud.set(watched, forKey: "watchedVideos")
        ud.set(last, forKey: "videoLastPlayed")
    }

    static func setWatched(_ isWatched: Bool, for url: URL) {
        let k = key(for: url)
        let ud = UserDefaults.standard
        var pos = (ud.dictionary(forKey: "resumePositions") as? [String: Double]) ?? [:]
        var watched = (ud.dictionary(forKey: "watchedVideos") as? [String: Bool]) ?? [:]
        pos[k] = nil
        watched[k] = isWatched ? true : nil
        ud.set(pos, forKey: "resumePositions")
        ud.set(watched, forKey: "watchedVideos")
    }

    static func clearResume(for url: URL) {
        let k = key(for: url)
        let ud = UserDefaults.standard
        var pos = (ud.dictionary(forKey: "resumePositions") as? [String: Double]) ?? [:]
        pos[k] = nil
        ud.set(pos, forKey: "resumePositions")
    }

    static func relocate(from oldURL: URL, to newURL: URL) {
        let oldK = key(for: oldURL)
        let newK = key(for: newURL)
        guard oldK != newK else { return }
        let ud = UserDefaults.standard
        for dictKey in ["resumePositions", "videoDurations", "watchedVideos", "videoLastPlayed"] {
            guard var dict = ud.dictionary(forKey: dictKey) else { continue }
            if let val = dict.removeValue(forKey: oldK) {
                dict[newK] = val
                ud.set(dict, forKey: dictKey)
            }
        }
    }

    static func remove(for url: URL) {
        let k = key(for: url)
        let ud = UserDefaults.standard
        for dictKey in ["resumePositions", "videoDurations", "watchedVideos", "videoLastPlayed"] {
            guard var dict = ud.dictionary(forKey: dictKey) else { continue }
            if dict.removeValue(forKey: k) != nil {
                ud.set(dict, forKey: dictKey)
            }
        }
    }
}

// MARK: - Download models

struct HLSQualityPrompt: Identifiable {
    let id = UUID()
    let url: URL
    let headers: [String: String]
    let title: String?
    let variants: [HLSVariant]
    let toVault: Bool
}

struct DownloadItem: Identifiable {
    enum Kind: String { case file, hls, hlsDirect }
    var id = UUID()
    var name: String
    var kind: Kind = .file
    var toVault = false
    var progress = 0.0
    var done = false
    var failed = false
    var paused = false
    var resumeData: Data?
}

struct LibraryEntry: Identifiable {
    let id: String
    let name: String
    let playURL: URL
    let isHLS: Bool
    let isVault: Bool
    let fileURL: URL?   // nil for offline HLS packages
    let sizeBytes: Int64
    let date: Date
}

struct LibraryContents {
    var folders: [URL]
    var entries: [LibraryEntry]
}

final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate, AVAssetDownloadDelegate {
    @Published var active: [DownloadItem] = []
    @Published var revision = 0
    @Published var pendingQualityPrompt: HLSQualityPrompt?
    private var session: URLSession!
    private var hlsSession: AVAssetDownloadURLSession!
    private var running: [UUID: URLSessionTask] = [:]
    private var requests: [UUID: URLRequest] = [:]
    private var pauseTokens: [UUID: Int] = [:]
    private var pendingHLSPackages: [UUID: URL] = [:]
    private var hlsTasks: [UUID: Task<Void, Never>] = [:]
    private var cache: [String: LibraryContents] = [:]
    private let exts = ["mp4", "m4v", "mov", "webm"]

    private var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private var home: URL { URL(fileURLWithPath: NSHomeDirectory()) }

    var vaultDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("PrivateVault", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            try? dir.setResourceValues(rv)
        }
        return dir
    }

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.background(withIdentifier: "grabvid.files")
        cfg.sessionSendsLaunchEvents = true
        cfg.isDiscretionary = false
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
        let hcfg = URLSessionConfiguration.background(withIdentifier: "grabvid.hls")
        hcfg.allowsCellularAccess = !UserDefaults.standard.bool(forKey: "wifiOnly")
        hlsSession = AVAssetDownloadURLSession(configuration: hcfg, assetDownloadDelegate: self, delegateQueue: .main)
        restore()
    }

    // MARK: task bookkeeping

    private func tag(_ item: DownloadItem) -> String {
        "\(item.id.uuidString)|\(item.kind.rawValue)|\(item.toVault ? "1" : "0")|\(item.name)"
    }

    private func meta(_ t: URLSessionTask) -> (id: UUID, kind: DownloadItem.Kind, toVault: Bool, name: String)? {
        guard let s = t.taskDescription else { return nil }
        let p = s.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        if p.count == 4,
           let id = UUID(uuidString: p[0]),
           let k = DownloadItem.Kind(rawValue: p[1]),
           (p[2] == "0" || p[2] == "1") {
            return (id, k, p[2] == "1", p[3])
        }
        let legacy = s.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard legacy.count == 3,
              let id = UUID(uuidString: legacy[0]),
              let k = DownloadItem.Kind(rawValue: legacy[1]) else { return nil }
        return (id, k, false, legacy[2])
    }

    private func restore() {
        session.getAllTasks { [weak self] tasks in
            DispatchQueue.main.async { tasks.forEach { self?.adopt($0) } }
        }
        hlsSession.getAllTasks { [weak self] tasks in
            DispatchQueue.main.async { tasks.forEach { self?.adopt($0) } }
        }
    }

    private func adopt(_ t: URLSessionTask) {
        guard let m = meta(t), !active.contains(where: { $0.id == m.id }) else { return }
        var item = DownloadItem(id: m.id, name: m.name, kind: m.kind, toVault: m.toVault)
        if t.countOfBytesExpectedToReceive > 0 {
            item.progress = Double(t.countOfBytesReceived) / Double(t.countOfBytesExpectedToReceive)
        }
        if let req = t.originalRequest ?? t.currentRequest {
            requests[m.id] = req
        }
        active.append(item)
        running[m.id] = t
    }

    // MARK: starting, pausing, cancelling

    func start(url: URL, headers: [String: String], name: String? = nil, toVault: Bool = false) {
        var req = URLRequest(url: url)
        req.allowsCellularAccess = !UserDefaults.standard.bool(forKey: "wifiOnly")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if req.value(forHTTPHeaderField: "User-Agent") == nil {
            req.setValue(appUserAgent, forHTTPHeaderField: "User-Agent")
        }
        let item = DownloadItem(name: name ?? displayName(url), toVault: toVault)
        let task = session.downloadTask(with: req)
        task.taskDescription = tag(item)
        requests[item.id] = req
        running[item.id] = task
        active.insert(item, at: 0)
        task.resume()
    }

    func togglePause(_ id: UUID) {
        guard let i = active.firstIndex(where: { $0.id == id }) else { return }
        let item = active[i]
        if item.paused {
            pauseTokens[id] = (pauseTokens[id] ?? 0) + 1
            active[i].paused = false
            switch item.kind {
            case .hls:
                running[id]?.resume()
            case .file:
                let task: URLSessionDownloadTask
                if let d = item.resumeData {
                    task = session.downloadTask(withResumeData: d)
                } else if let r = requests[id] {
                    task = session.downloadTask(with: r)
                } else {
                    active[i].failed = true
                    return
                }
                task.taskDescription = tag(item)
                running[id] = task
                active[i].resumeData = nil
                task.resume()
            case .hlsDirect:
                break
            }
        } else {
            switch item.kind {
            case .file:
                let token = (pauseTokens[id] ?? 0) + 1
                pauseTokens[id] = token
                active[i].paused = true
                active[i].resumeData = nil
                (running[id] as? URLSessionDownloadTask)?.cancel(byProducingResumeData: { [weak self] data in
                    DispatchQueue.main.async {
                        guard let self = self,
                              self.pauseTokens[id] == token,
                              let j = self.active.firstIndex(where: { $0.id == id }),
                              self.active[j].paused else { return }
                        self.active[j].resumeData = data
                    }
                })
            case .hls:
                active[i].paused = true
                running[id]?.suspend()
            case .hlsDirect:
                break
            }
        }
    }

    func cancel(_ id: UUID) {
        hlsTasks[id]?.cancel()
        hlsTasks[id] = nil
        running[id]?.cancel()
        running[id] = nil
        requests[id] = nil
        pauseTokens[id] = nil
        if let pkg = pendingHLSPackages.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: pkg)
        }
        active.removeAll { $0.id == id }
    }

    // MARK: HLS (with pre-download quality selector)

    /// Inspects HLS master variants first; prompts the user if multiple qualities exist.
    func requestHLS(url: URL, headers: [String: String], title: String?, toVault: Bool = false) {
        Task {
            let variants = await HLSFetcher.variants(url: url, headers: headers)
            await MainActor.run {
                if variants.count > 1 {
                    self.pendingQualityPrompt = HLSQualityPrompt(
                        url: url, headers: headers, title: title, variants: variants, toVault: toVault
                    )
                } else {
                    self.startHLS(url: url, headers: headers, title: title, toVault: toVault)
                }
            }
        }
    }

    /// fMP4 streams are joined into one .mp4 file; everything else is saved as an offline package.
    func startHLS(url: URL, headers: [String: String], title: String?,
                  preferredBandwidth: Int? = nil, qualityTag: String? = nil, toVault: Bool = false) {
        var baseTitle = title ?? (url.host ?? "Stream")
        if let q = qualityTag, !q.isEmpty, !baseTitle.contains("(\(q))") {
            baseTitle += " (\(q))"
        }
        let item = DownloadItem(name: baseTitle, kind: .hls, toVault: toVault)
        let id = item.id
        active.insert(item, at: 0)
        Task {
            let plan = try? await HLSFetcher.plan(url: url, headers: headers, preferredBandwidth: preferredBandwidth)
            await MainActor.run {
                guard self.active.contains(where: { $0.id == id }) else { return }
                if let p = plan, p.fmp4, !p.encrypted {
                    self.runDirect(id, p, headers, toVault: toVault)
                } else {
                    self.runPackage(id, url, headers, preferredBandwidth: preferredBandwidth)
                }
            }
        }
    }

    private func runPackage(_ id: UUID, _ url: URL, _ headers: [String: String], preferredBandwidth: Int?) {
        guard let i = active.firstIndex(where: { $0.id == id }) else { return }
        var opts: [String: Any] = [:]
        if !headers.isEmpty { opts["AVURLAssetHTTPHeaderFieldsKey"] = headers }
        let asset = AVURLAsset(url: url, options: opts)
        var dlOpts: [String: Any]?
        if let bw = preferredBandwidth, bw > 0 {
            dlOpts = [AVAssetDownloadTaskMinimumRequiredMediaBitrateKey: NSNumber(value: max(1, bw - 50_000))]
        }
        guard let task = hlsSession.makeAssetDownloadTask(asset: asset, assetTitle: active[i].name,
                                                          assetArtworkData: nil, options: dlOpts) else {
            active[i].failed = true
            return
        }
        task.taskDescription = tag(active[i])
        running[id] = task
        task.resume()
    }

    private func runDirect(_ id: UUID, _ plan: HLSPlan, _ headers: [String: String], toVault: Bool) {
        guard let i = active.firstIndex(where: { $0.id == id }) else { return }
        active[i].kind = .hlsDirect
        let name = active[i].name
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        hlsTasks[id] = Task {
            do {
                try await HLSFetcher.download(plan: plan, headers: headers, to: tmp) { p in
                    DispatchQueue.main.async { self.setProgress(id, p) }
                }
                try Task.checkCancellation()
                await MainActor.run { self.finishDirect(id, name: name, tmp: tmp, toVault: toVault) }
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                await MainActor.run { self.failItem(id) }
            }
        }
    }

    private func setProgress(_ id: UUID, _ p: Double) {
        if let i = active.firstIndex(where: { $0.id == id }) { active[i].progress = p }
    }

    private func failItem(_ id: UUID) {
        if let i = active.firstIndex(where: { $0.id == id }) { active[i].failed = true }
        hlsTasks[id] = nil
    }

    private func finishDirect(_ id: UUID, name: String, tmp: URL, toVault: Bool) {
        let filename = name.lowercased().hasSuffix(".mp4") ? name : name + ".mp4"
        let dest = uniqueURL(filename, in: toVault ? vaultDir : docs)
        do {
            try FileManager.default.moveItem(at: tmp, to: dest)
            active.removeAll { $0.id == id }
            refreshLibrary()
            if !toVault && UserDefaults.standard.bool(forKey: "saveToPhotos") { saveToPhotos(dest) }
        } catch {
            failItem(id)
        }
        hlsTasks[id] = nil
    }

    // MARK: library & Private Vault

    private func hlsStore() -> [[String: String]] {
        (UserDefaults.standard.array(forKey: "hlsLibrary") as? [[String: String]]) ?? []
    }

    func refreshLibrary() {
        cache.removeAll()
        revision += 1
    }

    func contents(of dir: URL?, isVault: Bool = false) -> LibraryContents {
        let targetDir = isVault ? vaultDir : (dir ?? docs)
        let key = isVault ? "vault://" : (dir?.path ?? "/")
        if let c = cache[key] { return c }
        let keys: [URLResourceKey] = [.creationDateKey, .isDirectoryKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: targetDir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        var folders: [URL] = []
        var entries: [LibraryEntry] = []
        for u in urls {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true {
                if !isVault { folders.append(u) }
                continue
            }
            guard exts.contains(u.pathExtension.lowercased()) else { continue }
            let size = Int64(v?.fileSize ?? 0)
            entries.append(LibraryEntry(id: u.path, name: u.lastPathComponent, playURL: u,
                                        isHLS: false, isVault: isVault,
                                        fileURL: u, sizeBytes: size,
                                        date: v?.creationDate ?? .distantPast))
        }
        if dir == nil {
            for d in hlsStore() {
                let entryInVault = (d["vault"] == "1")
                guard entryInVault == isVault else { continue }
                let rawPath = d["path"] ?? ""
                guard !rawPath.isEmpty else { continue }
                let trimmed = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
                let relURL = home.appendingPathComponent(trimmed)
                let url = FileManager.default.fileExists(atPath: relURL.path) ? relURL : URL(fileURLWithPath: rawPath)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                entries.append(LibraryEntry(id: rawPath, name: d["name"] ?? "Stream", playURL: url,
                                            isHLS: true, isVault: isVault, fileURL: nil, sizeBytes: 0,
                                            date: Date(timeIntervalSince1970: Double(d["date"] ?? "") ?? 0)))
            }
        }
        folders.sort { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
        entries.sort { $0.date > $1.date }
        let c = LibraryContents(folders: folders, entries: entries)
        cache[key] = c
        return c
    }

    /// Returns all non-vault videos across root and user folders, ordered by most recently watched for "Continue Watching".
    func continueWatchingEntries() -> [(entry: LibraryEntry, info: PlaybackInfo)] {
        let root = contents(of: nil, isVault: false)
        var all = root.entries
        for f in root.folders {
            all += contents(of: f, isVault: false).entries
        }
        var activeList: [(LibraryEntry, PlaybackInfo)] = []
        for e in all {
            let inf = PlaybackTracker.info(for: e.playURL)
            if inf.isInProgress {
                activeList.append((e, inf))
            }
        }
        return activeList.sorted {
            ($0.1.lastPlayed ?? $0.0.date) > ($1.1.lastPlayed ?? $1.0.date)
        }
    }

    func allFolders() -> [URL] { contents(of: nil).folders }

    func createFolder(_ name: String) {
        guard let n = cleanName(name) else { return }
        try? FileManager.default.createDirectory(at: docs.appendingPathComponent(n), withIntermediateDirectories: false)
        refreshLibrary()
    }

    func deleteFolder(_ url: URL) {
        let items = contents(of: url).entries
        items.forEach { PlaybackTracker.remove(for: $0.playURL) }
        try? FileManager.default.removeItem(at: url)
        refreshLibrary()
    }

    func delete(_ e: LibraryEntry) {
        PlaybackTracker.remove(for: e.playURL)
        if let f = e.fileURL {
            try? FileManager.default.removeItem(at: f)
        } else {
            try? FileManager.default.removeItem(at: e.playURL)
            let rest = hlsStore().filter { ($0["path"] ?? "") != e.id }
            UserDefaults.standard.set(rest, forKey: "hlsLibrary")
        }
        refreshLibrary()
    }

    func rename(_ e: LibraryEntry, to newName: String) {
        guard var n = cleanName(newName) else { return }
        if let f = e.fileURL {
            let ext = f.pathExtension
            if !n.lowercased().hasSuffix("." + ext.lowercased()) { n += "." + ext }
            let dest = f.deletingLastPathComponent().appendingPathComponent(n)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.moveItem(at: f, to: dest)
                PlaybackTracker.relocate(from: f, to: dest)
            }
        } else {
            var store = hlsStore()
            if let i = store.firstIndex(where: { ($0["path"] ?? "") == e.id }) {
                store[i]["name"] = n
                UserDefaults.standard.set(store, forKey: "hlsLibrary")
            }
        }
        refreshLibrary()
    }

    func move(_ e: LibraryEntry, to dir: URL?) {
        guard let f = e.fileURL else { return }
        let target = dir ?? docs
        let dest = uniqueURL(f.lastPathComponent, in: target)
        if dest.resolvingSymlinksInPath() == f.resolvingSymlinksInPath() { return }
        if (try? FileManager.default.moveItem(at: f, to: dest)) != nil {
            PlaybackTracker.relocate(from: f, to: dest)
        }
        refreshLibrary()
    }

    func setVault(_ toVault: Bool, for e: LibraryEntry) {
        if let f = e.fileURL {
            let target = toVault ? vaultDir : docs
            let dest = uniqueURL(f.lastPathComponent, in: target)
            if dest.resolvingSymlinksInPath() == f.resolvingSymlinksInPath() { return }
            if (try? FileManager.default.moveItem(at: f, to: dest)) != nil {
                PlaybackTracker.relocate(from: f, to: dest)
            }
        } else {
            var store = hlsStore()
            if let i = store.firstIndex(where: { ($0["path"] ?? "") == e.id }) {
                store[i]["vault"] = toVault ? "1" : "0"
                UserDefaults.standard.set(store, forKey: "hlsLibrary")
            }
        }
        refreshLibrary()
    }

    // MARK: helpers

    private func displayName(_ url: URL) -> String {
        let raw = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        var n = (raw.isEmpty || raw == "/") ? "video-\(Int(Date().timeIntervalSince1970))" : (cleanName(raw) ?? "video-\(Int(Date().timeIntervalSince1970))")
        if !exts.contains((n as NSString).pathExtension.lowercased()) { n += ".mp4" }
        return n
    }

    private func uniqueURL(_ name: String, in directory: URL? = nil) -> URL {
        let dir = directory ?? docs
        var dest = dir.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var i = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent("\(base) (\(i)).\(ext)")
            i += 1
        }
        return dest
    }

    private func saveToPhotos(_ url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }, completionHandler: { _, _ in })
        }
    }

    // MARK: delegates (callbacks arrive on the main queue)

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let id = session.configuration.identifier ?? ""
        DispatchQueue.main.async {
            AppDelegate.bgCompletions.removeValue(forKey: id)?()
        }
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        guard e > 0, let m = meta(t) else { return }
        setProgress(m.id, Double(w) / Double(e))
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
        guard let m = meta(t) else { return }
        if let http = t.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            failItem(m.id)
            return
        }
        let dest = uniqueURL(m.name, in: m.toVault ? vaultDir : docs)
        do {
            try FileManager.default.moveItem(at: loc, to: dest)
            if let i = active.firstIndex(where: { $0.id == m.id }) {
                active[i].done = true
                active[i].progress = 1
            }
            refreshLibrary()
            if !m.toVault && UserDefaults.standard.bool(forKey: "saveToPhotos") { saveToPhotos(dest) }
        } catch {
            failItem(m.id)
        }
    }

    func urlSession(_ s: URLSession, assetDownloadTask t: AVAssetDownloadTask,
                    didLoad timeRange: CMTimeRange, totalTimeRangesLoaded loaded: [NSValue],
                    timeRangeExpectedToLoad expected: CMTimeRange) {
        guard let m = meta(t) else { return }
        let done = loaded.reduce(0.0) { $0 + ($1.timeRangeValue.duration.seconds.isFinite ? $1.timeRangeValue.duration.seconds : 0) }
        let total = expected.duration.seconds
        if total.isFinite && total > 0 { setProgress(m.id, min(done / total, 1)) }
    }

    func urlSession(_ s: URLSession, assetDownloadTask t: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        guard let m = meta(t) else { return }
        pendingHLSPackages[m.id] = location
    }

    private func relativePathFromHome(_ url: URL) -> String {
        let full = url.resolvingSymlinksInPath().path
        let homePath = home.resolvingSymlinksInPath().path
        var rel = full
        if rel.hasPrefix(homePath) {
            rel = String(rel.dropFirst(homePath.count))
        }
        while rel.hasPrefix("/") { rel.removeFirst() }
        return rel
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let m = meta(task), let i = active.firstIndex(where: { $0.id == m.id }) else { return }
        if active[i].paused { return }
        if let pkg = pendingHLSPackages.removeValue(forKey: m.id) {
            if error == nil {
                let rel = relativePathFromHome(pkg)
                var store = hlsStore()
                store.append([
                    "name": m.name,
                    "path": rel,
                    "date": String(Date().timeIntervalSince1970),
                    "vault": m.toVault ? "1" : "0"
                ])
                UserDefaults.standard.set(store, forKey: "hlsLibrary")
                active[i].done = true
                active[i].progress = 1
                refreshLibrary()
            } else {
                try? FileManager.default.removeItem(at: pkg)
            }
        }
        if active[i].done {
            active.remove(at: i)
            running[m.id] = nil
            requests[m.id] = nil
            pauseTokens[m.id] = nil
            return
        }
        if error != nil { active[i].failed = true }
        running[m.id] = nil
    }
}

// MARK: - Thumbnails for the library

enum Thumbs {
    private static var dir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("thumbs")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func load(for url: URL) async -> UIImage? {
        let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let stamp = "\(url.path)|\(vals?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(vals?.fileSize ?? 0)"
        let key = SHA256.hash(data: Data(stamp.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = dir.appendingPathComponent(key + ".jpg")
        if let d = try? Data(contentsOf: file), let img = UIImage(data: d) { return img }
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 320)
        let dur = (try? await asset.load(.duration))?.seconds ?? 0
        let t = CMTime(seconds: dur.isFinite && dur > 20 ? dur * 0.1 : 1, preferredTimescale: 600)
        guard let cg = try? await gen.image(at: t).image else { return nil }
        let img = UIImage(cgImage: cg)
        try? img.jpegData(compressionQuality: 0.72)?.write(to: file)
        return img
    }
}
