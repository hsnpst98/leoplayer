import SwiftUI
import WebKit

private let privateTint = Color(red: 0.68, green: 0.48, blue: 1.0)

struct WebContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ ui: WKWebView, context: Context) {}
}

struct BrowserView: View {
    @StateObject private var store = BrowserStore()
    @State private var showTabs = false
    @State private var showBookmarks = false

    var body: some View {
        TabScreen(store: store, tab: store.current, showTabs: $showTabs, showBookmarks: $showBookmarks)
            .id(store.selected)
            .sheet(isPresented: $showTabs) { TabsSheet(store: store, isPresented: $showTabs) }
            .sheet(isPresented: $showBookmarks) { BookmarksSheet(store: store, isPresented: $showBookmarks) }
    }
}

struct TabScreen: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    @Binding var showTabs: Bool
    @Binding var showBookmarks: Bool
    @EnvironmentObject var dm: DownloadManager
    @EnvironmentObject var player: PlayerCoordinator
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 8) {
                    if tab.isPrivate {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(privateTint)
                    }
                    TextField(tab.isPrivate ? "Private search or address" : "Search or enter address", text: $tab.address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.webSearch)
                        .submitLabel(.go)
                        .focused($focused)
                        .onChange(of: focused) { tab.isEditingAddress = $0 }
                        .onSubmit { tab.load(tab.address); focused = false }
                    if tab.desktopMode {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(red: 0.42, green: 0.64, blue: 1.0))
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .background(tab.isPrivate ? Color(red: 0.16, green: 0.11, blue: 0.24) : Color(white: 0.12))
                .overlay(
                    Capsule().strokeBorder(tab.isPrivate ? privateTint.opacity(0.45) : Color.clear, lineWidth: 0.8)
                )
                .clipShape(Capsule())

                Menu {
                    Button {
                        tab.toggleDesktopMode()
                    } label: {
                        Label(tab.desktopMode ? "Request Mobile Site" : "Request Desktop Site",
                              systemImage: tab.desktopMode ? "iphone" : "desktopcomputer")
                    }
                    Button {
                        store.toggleBookmark(title: tab.title, url: tab.address)
                    } label: {
                        Label(store.isBookmarked(tab.address) ? "Remove Bookmark" : "Add Bookmark",
                              systemImage: store.isBookmarked(tab.address) ? "star.slash" : "star")
                    }
                    .disabled(tab.address.isEmpty)
                    Divider()
                    Button {
                        store.newTab(isPrivate: !tab.isPrivate)
                    } label: {
                        Label(tab.isPrivate ? "New Normal Tab" : "New Private Tab",
                              systemImage: tab.isPrivate ? "globe" : "hand.raised.fill")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(width: 36, height: 42)
                }

                Button { tab.webView.reload() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 36, height: 42)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)

            ZStack {
                WebContainer(webView: tab.webView)
                if !tab.started { StartView(store: store, tab: tab) }
            }

            HStack {
                Button { tab.webView.goBack() } label: {
                    Image(systemName: "chevron.left").frame(width: 48, height: 44)
                }.disabled(!tab.canGoBack)
                Button { tab.webView.goForward() } label: {
                    Image(systemName: "chevron.right").frame(width: 48, height: 44)
                }.disabled(!tab.canGoForward)
                Spacer()
                Button { tab.sharePage(dm: dm, player: player) } label: {
                    Image(systemName: "square.and.arrow.up").frame(width: 48, height: 44)
                }.disabled(!tab.started)
                Spacer()
                Button { showBookmarks = true } label: {
                    Image(systemName: "book").frame(width: 48, height: 44)
                }
                Button { showTabs = true } label: {
                    Image(systemName: "square.on.square")
                        .foregroundStyle(tab.isPrivate ? privateTint : .accentColor)
                        .frame(width: 48, height: 44)
                        .overlay(
                            Text("\(store.tabs.count)")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(tab.isPrivate ? privateTint : .accentColor)
                                .offset(x: -1, y: 1)
                        )
                }
            }
            .padding(.horizontal, 12)
            .background(tab.isPrivate ? Color(red: 0.09, green: 0.06, blue: 0.14) : Color(white: 0.07))
        }
        .sheet(isPresented: $tab.showSheet) {
            CandidateSheet(tab: tab).environmentObject(dm).environmentObject(player)
                .presentationDetents([.medium, .large])
        }
        .alert("Can't download this video", isPresented: $tab.showUnsupported) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This site delivers the video in pieces (blob or protected stream), which this version can't capture.")
        }
    }
}

struct StartView: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    private let fallback = ["wikipedia.org", "archive.org", "vimeo.com"]
    private let cols = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        VStack(spacing: 24) {
            if tab.isPrivate {
                VStack(spacing: 10) {
                    Image(systemName: "hand.raised.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(privateTint)
                    Text("Private Browsing").font(.system(size: 28, weight: .bold))
                    Text("Pages opened in this tab leave no history, cookies, or cache behind.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            } else {
                Text("GrabVid").font(.system(size: 34, weight: .bold))
                Text("Open any site, tap a video, and download it.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            LazyVGrid(columns: cols, spacing: 16) {
                if store.bookmarks.isEmpty {
                    ForEach(fallback, id: \.self) { s in tile(s, s) }
                } else {
                    ForEach(store.bookmarks.prefix(8)) { b in tile(b.title, b.url) }
                }
            }
            Button {
                store.newTab(isPrivate: !tab.isPrivate)
            } label: {
                Label(tab.isPrivate ? "Switch to Normal Tab" : "Open Private Tab",
                      systemImage: tab.isPrivate ? "globe" : "hand.raised.fill")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }
            .foregroundStyle(tab.isPrivate ? .white : privateTint)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(tab.isPrivate
                    ? Color(red: 0.06, green: 0.04, blue: 0.10)
                    : Color(red: 0.04, green: 0.05, blue: 0.07))
    }

    private func tile(_ label: String, _ target: String) -> some View {
        Button { tab.load(target) } label: {
            VStack(spacing: 8) {
                Image(systemName: "globe").font(.title2)
                    .frame(width: 56, height: 56)
                    .background(Color(white: 0.12)).clipShape(Circle())
                Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

struct CandidateSheet: View {
    @ObservedObject var tab: BrowserTab
    @EnvironmentObject var dm: DownloadManager
    @EnvironmentObject var player: PlayerCoordinator
    @State private var saveInVault = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $saveInVault) {
                        Label("Save directly to Private Vault", systemImage: "lock.shield")
                    }
                }
                Section("Detected Streams") {
                    ForEach(tab.candidates) { c in
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.isHLS ? "HLS Stream (Quality Selectable)" : c.label).font(.headline)
                                Text(c.url.host ?? "").font(.caption).foregroundStyle(.secondary)
                                Text(c.url.lastPathComponent).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            HStack(spacing: 10) {
                                Button("Play") {
                                    tab.showSheet = false
                                    tab.play(c, in: player)
                                }.buttonStyle(.bordered)
                                Button(c.isHLS ? "Choose Quality…" : "Download") {
                                    tab.download(c, to: dm, toVault: saveInVault)
                                    tab.showSheet = false
                                }.buttonStyle(.borderedProminent)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Video detected")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { saveInVault = tab.isPrivate }
        }
    }
}

struct TabsSheet: View {
    @ObservedObject var store: BrowserStore
    @Binding var isPresented: Bool
    @State private var privateFilter = false

    private var visibleTabs: [BrowserTab] {
        store.tabs.filter { $0.isPrivate == privateFilter }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Picker("Tab Mode", selection: $privateFilter) {
                    Text("Normal (\(store.tabs.filter { !$0.isPrivate }.count))").tag(false)
                    Text("Private (\(store.tabs.filter { $0.isPrivate }.count))").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                List {
                    if visibleTabs.isEmpty {
                        Text(privateFilter
                             ? "No private tabs open. Tap + to start browsing privately."
                             : "No normal tabs open.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(visibleTabs) { t in
                        Button {
                            store.selected = t.id
                            isPresented = false
                        } label: {
                            HStack {
                                if t.isPrivate {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.caption)
                                        .foregroundStyle(privateTint)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.title.isEmpty ? (t.isPrivate ? "Private tab" : "New tab") : t.title)
                                        .lineLimit(1)
                                    Text(t.webView.url?.host ?? (t.desktopMode ? "Desktop mode" : ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if t.id == store.selected { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    .onDelete { idx in idx.map { visibleTabs[$0].id }.forEach { store.close($0) } }

                    if privateFilter && !visibleTabs.isEmpty {
                        Button("Close All Private Tabs", role: .destructive) {
                            store.closeAllPrivateTabs()
                        }
                    }
                }
            }
            .navigationTitle(privateFilter ? "Private Tabs" : "Tabs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Done") { isPresented = false }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        store.newTab(isPrivate: privateFilter)
                        isPresented = false
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .onAppear { privateFilter = store.current.isPrivate }
        }
        .presentationDetents([.medium, .large])
    }
}

struct BookmarksSheet: View {
    @ObservedObject var store: BrowserStore
    @Binding var isPresented: Bool
    @State private var mode = 0

    var body: some View {
        NavigationStack {
            VStack {
                Picker("", selection: $mode) {
                    Text("Bookmarks").tag(0)
                    Text("History").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                List {
                    if mode == 0 {
                        if store.bookmarks.isEmpty {
                            Text("Use the menu in the address bar to bookmark a page.").foregroundStyle(.secondary)
                        }
                        ForEach(store.bookmarks) { b in row(b.title, b.url) }
                            .onDelete { store.removeBookmarks(at: $0) }
                    } else {
                        if store.history.isEmpty {
                            Text("No browsing history yet. Private tabs never record history.").foregroundStyle(.secondary)
                        }
                        ForEach(store.history) { h in row(h.title, h.url) }
                        if !store.history.isEmpty {
                            Button("Clear history", role: .destructive) { store.clearHistory() }
                        }
                    }
                }
            }
            .navigationTitle(mode == 0 ? "Bookmarks" : "History")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ title: String, _ url: String) -> some View {
        Button {
            store.current.load(url)
            isPresented = false
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                Text(url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}
