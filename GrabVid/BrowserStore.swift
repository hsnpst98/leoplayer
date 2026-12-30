import SwiftUI
import WebKit

extension Notification.Name {
    static let adBlockReady = Notification.Name("grabvid.adBlockReady")
}

struct Bookmark: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: String
}

struct HistoryEntry: Codable, Identifiable {
    var id = UUID()
    var title: String
    var url: String
    var date: Date
}

// MARK: - Ad blocker (WebKit content rules + cosmetic hiding + popup blocking in tab delegate)

final class AdBlocker {
    static let shared = AdBlocker()
    private(set) var ruleList: WKContentRuleList?
    var enabled: Bool { UserDefaults.standard.bool(forKey: "adBlock") }

    private let domains = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.google.com",
        "adnxs.com", "adsrvr.org", "taboola.com", "outbrain.com", "popads.net", "popcash.net",
        "exoclick.com", "exosrv.com", "juicyads.com", "trafficjunky.com", "adsterra.com",
        "propellerads.com", "onclickads.net", "hilltopads.net", "clickadu.com", "mgid.com",
        "revcontent.com", "criteo.com", "pubmatic.com", "rubiconproject.com", "openx.net",
        "adform.net", "scorecardresearch.com", "adcash.com", "ad-maven.com", "bidvertiser.com",
        "yllix.com", "popunder.net", "tsyndicate.com", "realsrv.com", "magsrv.com",
        "ero-advertising.com", "trafficstars.com", "adxpansion.com", "plugrush.com",
        "smartadserver.com", "casalemedia.com", "moatads.com", "quantserve.com", "zedo.com",
        "histats.com", "acint.net", "a-ads.com", "coinzilla.com", "pushground.com", "richpush.co"
    ]

    func prepare() {
        guard ruleList == nil else { return }
        var rules: [[String: Any]] = domains.map { d in
            let escaped = d.replacingOccurrences(of: ".", with: "\\.")
            return ["trigger": ["url-filter": "^https?://([^/]+\\.)?\(escaped)[:/]",
                                "load-type": ["third-party"]],
                    "action": ["type": "block"]]
        }
        rules.append([
            "trigger": [
                "url-filter": "^https?://[^/]+/(popunder|adserver|adframe|banner_ads|popjs)[/?\\.]",
                "load-type": ["third-party"]
            ],
            "action": ["type": "block"]
        ])
        rules.append([
            "trigger": ["url-filter": "^https?://"],
            "action": [
                "type": "css-display-none",
                "selector": "ins.adsbygoogle, div[id^='google_ads_'], iframe[src*='doubleclick.net'], iframe[src*='exoclick.com'], div[class*='popunder'], .ad-banner-overlay"
            ]
        ])
        guard let data = try? JSONSerialization.data(withJSONObject: rules),
              let json = String(data: data, encoding: .utf8) else { return }
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "grabvid-ads-v2", encodedContentRuleList: json) { list, _ in
            DispatchQueue.main.async {
                self.ruleList = list
                NotificationCenter.default.post(name: .adBlockReady, object: nil)
            }
        }
    }
}

// MARK: - Script handler proxy (avoids a retain cycle with the web view)

final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

// MARK: - One browser tab

final class BrowserTab: NSObject, ObservableObject, Identifiable,
                        WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let id = UUID()
    let isPrivate: Bool
    let webView: WKWebView
    weak var store: BrowserStore?
    @Published var address = ""
    @Published var title = ""
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var started = false
    @Published var desktopMode = false
    @Published var candidates: [VideoCandidate] = []
    @Published var showSheet = false
    @Published var showUnsupported = false
    var isEditingAddress = false
    private var scanCollecting = false
    private var scannedURLs: [URL] = []

    init(isPrivate: Bool = false) {
        self.isPrivate = isPrivate
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        if isPrivate {
            config.websiteDataStore = .nonPersistent()
        }
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: detectorJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        if AdBlocker.shared.enabled, let l = AdBlocker.shared.ruleList { ucc.add(l) }
        config.userContentController = ucc
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        ucc.add(WeakScriptHandler(self), name: "grabvid")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        NotificationCenter.default.addObserver(self, selector: #selector(adReady),
                                               name: .adBlockReady, object: nil)
    }

    @objc private func adReady() {
        if AdBlocker.shared.enabled, let l = AdBlocker.shared.ruleList {
            webView.configuration.userContentController.add(l)
        }
    }

    func toggleDesktopMode() {
        desktopMode.toggle()
        webView.customUserAgent = desktopMode ? desktopUserAgent : nil
        webView.configuration.defaultWebpagePreferences.preferredContentMode = desktopMode ? .desktop : .mobile
        if webView.url != nil {
            webView.reloadFromOrigin()
        } else if !address.isEmpty {
            load(address)
        }
    }

    func load(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var url: URL?
        if t.contains(" ") || !t.contains(".") {
            let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=#"))
            let q = t.addingPercentEncoding(withAllowedCharacters: allowed) ?? t
            url = URL(string: "https://www.google.com/search?q=" + q)
        } else {
            let lower = t.lowercased()
            if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") { t = "https://" + t }
            url = URL(string: t)
        }
        if let url = url {
            started = true
            webView.load(URLRequest(url: url))
        }
    }

    private func sync() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        if !isEditingAddress, let u = webView.url?.absoluteString { address = u }
    }

    func webView(_ w: WKWebView, didCommit n: WKNavigation!) { sync() }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        sync()
        title = w.title ?? ""
        if !isPrivate, let u = w.url {
            store?.recordHistory(title: title, url: u.absoluteString)
        }
    }

    // Links that ask for a new window open in a new tab; script popups are ignored.
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration,
                 for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if a.targetFrame == nil, a.navigationType == .linkActivated, let u = a.request.url {
            store?.newTab(url: u, isPrivate: isPrivate)
        }
        return nil
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any] else { return }
        let urls = (d["urls"] as? [String] ?? []).compactMap { URL(string: $0) }
        let kind = d["kind"] as? String
        DispatchQueue.main.async {
            if kind == "scan" {
                guard self.scanCollecting else { return }
                for u in urls where !self.scannedURLs.contains(u) {
                    self.scannedURLs.append(u)
                }
                return
            }
            if urls.isEmpty {
                self.showUnsupported = true
            } else {
                self.candidates = urls.map { VideoCandidate(url: $0) }
                self.showSheet = true
            }
        }
    }

    func sharePage(dm: DownloadManager, player: PlayerCoordinator) {
        guard let pageURL = webView.url ?? URL(string: address) else { return }
        scanCollecting = true
        scannedURLs = []
        if ["mp4", "m4v", "mov", "webm", "m3u8"].contains(pageURL.pathExtension.lowercased()) {
            scannedURLs.append(pageURL)
        }
        webView.evaluateJavaScript("window.__grabvidTriggerShare && window.__grabvidTriggerShare()", completionHandler: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self = self else { return }
            self.scanCollecting = false
            let cands = self.scannedURLs.map { VideoCandidate(url: $0) }
            var acts: [UIActivity] = []
            if let first = cands.first {
                let dlTitle = first.isHLS ? "Download Video (Select Quality)" : "Download Video (\(first.label))"
                acts.append(ClosureActivity(id: "grabvid.download.primary", title: dlTitle, systemImage: "arrow.down.circle") { [weak self] in
                    guard let self = self else { return }
                    self.download(first, to: dm, toVault: self.isPrivate)
                })
                if !self.isPrivate {
                    acts.append(ClosureActivity(id: "grabvid.download.vault", title: "Download to Private Vault", systemImage: "lock.shield") { [weak self] in
                        self?.download(first, to: dm, toVault: true)
                    })
                }
                if cands.count > 1 {
                    acts.append(ClosureActivity(id: "grabvid.download.choose", title: "All Detected Videos (\(cands.count))…", systemImage: "film.stack") { [weak self] in
                        self?.candidates = cands
                        self?.showSheet = true
                    })
                }
                acts.append(ClosureActivity(id: "grabvid.play.primary", title: "Play in GrabVid", systemImage: "play.circle") { [weak self] in
                    self?.play(first, in: player)
                })
            }
            acts.append(ClosureActivity(
                id: "grabvid.desktop",
                title: self.desktopMode ? "Request Mobile Site" : "Request Desktop Site",
                systemImage: self.desktopMode ? "iphone" : "desktopcomputer"
            ) { [weak self] in
                self?.toggleDesktopMode()
            })
            if let store = self.store {
                let urlStr = pageURL.absoluteString
                let bookmarked = store.isBookmarked(urlStr)
                let pageTitle = self.title
                acts.append(ClosureActivity(
                    id: "grabvid.bookmark",
                    title: bookmarked ? "Remove Bookmark" : "Add Bookmark",
                    systemImage: bookmarked ? "star.slash" : "star"
                ) { [weak store] in
                    store?.toggleBookmark(title: pageTitle, url: urlStr)
                })
            }
            presentShareSheet(items: [pageURL], activities: acts)
        }
    }

    func requestHeaders(for url: URL, completion: @escaping ([String: String]) -> Void) {
        let referer = webView.url
        let ua = desktopMode ? desktopUserAgent : appUserAgent
        let host = (url.host ?? "").lowercased()
        let path = url.path.isEmpty ? "/" : url.path
        let isHTTPS = url.scheme?.lowercased() == "https"
        let now = Date()
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            let mine = cookies.filter { ck in
                if ck.isSecure && !isHTTPS { return false }
                if let exp = ck.expiresDate, exp <= now { return false }
                let d = ck.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                guard !d.isEmpty, host == d || host.hasSuffix("." + d) else { return false }
                let cp = ck.path.isEmpty ? "/" : ck.path
                return path.hasPrefix(cp)
            }
            var h: [String: String] = ["User-Agent": ua]
            if let r = referer { h["Referer"] = r.absoluteString }
            if let c = HTTPCookie.requestHeaderFields(with: mine)["Cookie"] { h["Cookie"] = c }
            DispatchQueue.main.async { completion(h) }
        }
    }

    func download(_ c: VideoCandidate, to dm: DownloadManager, toVault: Bool = false) {
        let pageTitle = cleanName(webView.title)
        requestHeaders(for: c.url) { h in
            if c.isHLS {
                dm.requestHLS(url: c.url, headers: h, title: pageTitle, toVault: toVault)
            } else {
                var name: String?
                if let t = pageTitle {
                    let ext = c.url.pathExtension.lowercased()
                    name = t + "." + (["mp4", "m4v", "mov", "webm"].contains(ext) ? ext : "mp4")
                }
                dm.start(url: c.url, headers: h, name: name, toVault: toVault)
            }
        }
    }

    func play(_ c: VideoCandidate, in coordinator: PlayerCoordinator) {
        let t = webView.title
        requestHeaders(for: c.url) { h in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                coordinator.open(url: c.url, title: t, headers: h)
            }
        }
    }
}

final class ClosureActivity: UIActivity {
    private let typeId: UIActivity.ActivityType
    private let label: String
    private let symbol: String
    private let action: () -> Void

    init(id: String, title: String, systemImage: String, action: @escaping () -> Void) {
        self.typeId = UIActivity.ActivityType(rawValue: id)
        self.label = title
        self.symbol = systemImage
        self.action = action
        super.init()
    }

    override class var activityCategory: UIActivity.ActivityCategory { .action }
    override var activityType: UIActivity.ActivityType? { typeId }
    override var activityTitle: String? { label }
    override var activityImage: UIImage? { UIImage(systemName: symbol) }
    override func canPerform(withActivityItems activityItems: [Any]) -> Bool { true }
    override func perform() {
        action()
        activityDidFinish(true)
    }
}

func presentShareSheet(items: [Any], activities: [UIActivity] = []) {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
          let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? scene.windows.first?.rootViewController else { return }
    var top = root
    while let presented = top.presentedViewController { top = presented }
    let avc = UIActivityViewController(activityItems: items,
                                       applicationActivities: activities.isEmpty ? nil : activities)
    if let pop = avc.popoverPresentationController {
        pop.sourceView = top.view
        pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        pop.permittedArrowDirections = []
    }
    top.present(avc, animated: true)
}

func cleanName(_ s: String?) -> String? {
    guard var t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
    t = t.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)).joined(separator: "-")
    while t.hasPrefix(".") { t.removeFirst() }
    t = t.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return nil }
    return String(t.prefix(80))
}

// MARK: - Tabs, bookmarks, history

final class BrowserStore: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var selected = UUID()
    @Published var bookmarks: [Bookmark] = []
    @Published var history: [HistoryEntry] = []

    init() {
        if let d = UserDefaults.standard.data(forKey: "bookmarks"),
           let b = try? JSONDecoder().decode([Bookmark].self, from: d) { bookmarks = b }
        if let d = UserDefaults.standard.data(forKey: "history"),
           let h = try? JSONDecoder().decode([HistoryEntry].self, from: d) { history = h }
        newTab()
    }

    var current: BrowserTab { tabs.first { $0.id == selected } ?? tabs[0] }

    @discardableResult
    func newTab(url: URL? = nil, isPrivate: Bool = false) -> BrowserTab {
        let t = BrowserTab(isPrivate: isPrivate)
        t.store = self
        tabs.append(t)
        selected = t.id
        if let u = url { t.load(u.absoluteString) }
        return t
    }

    func close(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasPrivate = tabs[i].isPrivate
        tabs.remove(at: i)
        if tabs.isEmpty {
            newTab(isPrivate: false)
        } else if selected == id {
            if let sameKind = tabs.first(where: { $0.isPrivate == wasPrivate }) {
                selected = sameKind.id
            } else {
                selected = tabs[min(i, tabs.count - 1)].id
            }
        }
    }

    func closeAllPrivateTabs() {
        tabs.removeAll { $0.isPrivate }
        if tabs.isEmpty {
            newTab(isPrivate: false)
        } else if !tabs.contains(where: { $0.id == selected }) {
            selected = tabs[0].id
        }
    }

    func isBookmarked(_ url: String) -> Bool { bookmarks.contains { $0.url == url } }

    func toggleBookmark(title: String, url: String) {
        guard !url.isEmpty else { return }
        if let i = bookmarks.firstIndex(where: { $0.url == url }) {
            bookmarks.remove(at: i)
        } else {
            bookmarks.insert(Bookmark(title: title.isEmpty ? url : title, url: url), at: 0)
        }
        if let d = try? JSONEncoder().encode(bookmarks) { UserDefaults.standard.set(d, forKey: "bookmarks") }
    }

    func removeBookmarks(at offsets: IndexSet) {
        bookmarks.remove(atOffsets: offsets)
        if let d = try? JSONEncoder().encode(bookmarks) { UserDefaults.standard.set(d, forKey: "bookmarks") }
    }

    func recordHistory(title: String, url: String) {
        if history.first?.url == url { return }
        history.insert(HistoryEntry(title: title.isEmpty ? url : title, url: url, date: Date()), at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        saveHistory()
    }

    func clearHistory() {
        history = []
        saveHistory()
    }

    private func saveHistory() {
        if let d = try? JSONEncoder().encode(history) { UserDefaults.standard.set(d, forKey: "history") }
    }
}
