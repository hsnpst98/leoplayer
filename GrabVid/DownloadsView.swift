import SwiftUI

enum LibrarySortOrder: String, CaseIterable {
    case date = "Newest"
    case name = "Name"
    case size = "Size"
}

struct DownloadsView: View {
    var body: some View {
        NavigationStack { LibraryList(dir: nil, isVault: false) }
    }
}

struct LibraryList: View {
    let dir: URL?
    var isVault = false
    @EnvironmentObject var dm: DownloadManager
    @EnvironmentObject var player: PlayerCoordinator
    @EnvironmentObject var lock: AppLock
    @AppStorage("librarySort") private var sortRaw = LibrarySortOrder.date.rawValue
    @AppStorage("libraryGrid") private var isGrid = false
    @State private var searchText = ""
    @State private var showOpenURL = false
    @State private var showNewFolder = false
    @State private var folderName = ""
    @State private var renaming: LibraryEntry?
    @State private var renameText = ""
    @State private var moving: LibraryEntry?
    @State private var openVaultPush = false

    private var sortOrder: LibrarySortOrder {
        LibrarySortOrder(rawValue: sortRaw) ?? .date
    }

    private var inProgress: [DownloadItem] {
        dm.active.filter { !$0.done && ($0.toVault == isVault) }
    }

    private func sortedEntries(_ raw: [LibraryEntry]) -> [LibraryEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = q.isEmpty ? raw : raw.filter { $0.name.lowercased().contains(q) }
        switch sortOrder {
        case .date:
            return filtered.sorted { $0.date > $1.date }
        case .name:
            return filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .size:
            return filtered.sorted { $0.sizeBytes > $1.sizeBytes }
        }
    }

    private func filteredFolders(_ raw: [URL]) -> [URL] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return raw }
        return raw.filter { $0.lastPathComponent.lowercased().contains(q) }
    }

    var body: some View {
        let _ = dm.revision
        if isVault && !lock.vaultUnlocked {
            vaultLockedPlaceholder
        } else {
            mainList
        }
    }

    private var vaultLockedPlaceholder: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 46))
                .foregroundStyle(Color(red: 0.42, green: 0.64, blue: 1.0))
            Text("Private Vault is Locked").font(.headline)
            Text("Authenticate with Face ID or Passcode to view private videos.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("Unlock Vault") {
                lock.unlockVault()
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Private Vault")
    }

    private var mainList: some View {
        let c = dm.contents(of: dir, isVault: isVault)
        let entries = sortedEntries(c.entries)
        let folders = filteredFolders(c.folders)
        let continueItems = (dir == nil && !isVault && searchText.isEmpty) ? dm.continueWatchingEntries() : []

        return List {
            if !inProgress.isEmpty && (dir == nil || isVault) {
                Section("In progress") {
                    ForEach(inProgress) { item in ActiveRow(item: item) }
                }
            }

            if !continueItems.isEmpty {
                Section("Continue Watching") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(continueItems, id: \.entry.id) { pair in
                                ContinueWatchingCard(entry: pair.entry, info: pair.info) {
                                    player.open(url: pair.entry.playURL, title: pair.entry.name)
                                }
                                .contextMenu {
                                    Button {
                                        PlaybackTracker.setWatched(true, for: pair.entry.playURL)
                                        dm.refreshLibrary()
                                    } label: {
                                        Label("Mark as Watched", systemImage: "checkmark.circle")
                                    }
                                    Button(role: .destructive) {
                                        PlaybackTracker.clearResume(for: pair.entry.playURL)
                                        dm.refreshLibrary()
                                    } label: {
                                        Label("Remove from Row", systemImage: "xmark.circle")
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                }
            }

            if dir == nil && !isVault && (searchText.isEmpty || !folders.isEmpty) {
                Section("Folders") {
                    if searchText.isEmpty {
                        Button {
                            lock.unlockVault { ok in
                                if ok { openVaultPush = true }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: lock.vaultUnlocked ? "lock.open.fill" : "lock.shield.fill")
                                    .foregroundStyle(Color(red: 0.42, green: 0.64, blue: 1.0))
                                    .frame(width: 22)
                                Text("Private Vault").foregroundColor(.primary)
                                Spacer()
                                Text(lock.vaultUnlocked ? "\(dm.contents(of: nil, isVault: true).entries.count)" : "Face ID")
                                    .font(.caption).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    ForEach(folders, id: \.self) { f in
                        NavigationLink(destination: LibraryList(dir: f, isVault: false)) {
                            Label(f.lastPathComponent, systemImage: "folder")
                        }
                    }
                    .onDelete { idx in idx.map { folders[$0] }.forEach { dm.deleteFolder($0) } }
                }
            }

            Section(isVault ? "Private Videos" : "Videos") {
                if entries.isEmpty {
                    Text(searchText.isEmpty
                         ? (isVault ? "No private videos yet. Move any video here from its context menu."
                                    : "No videos here yet. Open a site, tap a video, and download it.")
                         : "No videos match \"\(searchText)\".")
                        .foregroundStyle(.secondary)
                } else if isGrid {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 14) {
                        ForEach(entries) { e in
                            LibraryGridCard(entry: e, playlist: entries)
                                .contextMenu { entryContextMenu(e) }
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                } else {
                    ForEach(entries) { e in
                        LibraryRow(entry: e, playlist: entries)
                            .contextMenu { entryContextMenu(e) }
                    }
                    .onDelete { idx in idx.map { entries[$0] }.forEach { dm.delete($0) } }
                }
            }
        }
        .searchable(text: $searchText, prompt: isVault ? "Search private vault" : "Search videos")
        .refreshable { dm.refreshLibrary() }
        .navigationTitle(isVault ? "Private Vault" : (dir?.lastPathComponent ?? "Library"))
        .navigationDestination(isPresented: $openVaultPush) {
            LibraryList(dir: nil, isVault: true)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if isVault {
                    Button {
                        lock.lockVault()
                        openVaultPush = false
                    } label: {
                        Image(systemName: "lock.fill")
                    }
                } else {
                    if dir == nil {
                        Button { folderName = ""; showNewFolder = true } label: { Image(systemName: "folder.badge.plus") }
                    }
                    Button { showOpenURL = true } label: { Image(systemName: "link.badge.plus") }
                }
                Menu {
                    Picker("View", selection: $isGrid) {
                        Label("List", systemImage: "list.bullet").tag(false)
                        Label("Grid", systemImage: "square.grid.2x2").tag(true)
                    }
                    Divider()
                    Picker("Sort by", selection: $sortRaw) {
                        ForEach(LibrarySortOrder.allCases, id: \.rawValue) { o in
                            Text(o.rawValue).tag(o.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: isGrid ? "square.grid.2x2" : "arrow.up.arrow.down.circle")
                }
            }
        }
        .sheet(isPresented: $showOpenURL) { OpenURLSheet() }
        .sheet(item: $moving) { e in MoveSheet(entry: e).environmentObject(dm) }
        .alert("New folder", isPresented: $showNewFolder) {
            TextField("Name", text: $folderName)
            Button("Create") { dm.createFolder(folderName) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") {
                if let e = renaming { dm.rename(e, to: renameText) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    @ViewBuilder
    private func entryContextMenu(_ e: LibraryEntry) -> some View {
        let info = PlaybackTracker.info(for: e.playURL)
        Button {
            PlaybackTracker.setWatched(!info.watched, for: e.playURL)
            dm.refreshLibrary()
        } label: {
            Label(info.watched ? "Mark as Unwatched" : "Mark as Watched",
                  systemImage: info.watched ? "eye.slash" : "checkmark.circle")
        }
        Button { renameText = e.name; renaming = e } label: {
            Label("Rename", systemImage: "pencil")
        }
        if !e.isHLS && !e.isVault {
            Button { moving = e } label: { Label("Move to folder", systemImage: "folder") }
        }
        Button {
            dm.setVault(!e.isVault, for: e)
        } label: {
            Label(e.isVault ? "Move out of Vault" : "Move to Private Vault",
                  systemImage: e.isVault ? "lock.open" : "lock.shield")
        }
        Button(role: .destructive) { dm.delete(e) } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}

struct ContinueWatchingCard: View {
    let entry: LibraryEntry
    let info: PlaybackInfo
    let onTap: () -> Void

    private var remainingLabel: String {
        if info.duration > info.position {
            let rem = max(0, info.duration - info.position)
            return "\(fmtTime(rem)) left"
        }
        return fmtTime(info.position)
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottom) {
                    ThumbView(url: entry.playURL, width: 152, height: 88)
                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            Text(remainingLabel)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.black.opacity(0.7), in: Capsule())
                                .padding(6)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.25))
                                Rectangle().fill(Color(red: 0.30, green: 0.55, blue: 1.0))
                                    .frame(width: geo.size.width * CGFloat(info.fraction))
                            }
                        }
                        .frame(height: 3.5)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                Text(entry.name)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .frame(width: 152, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }
}

struct ThumbView: View {
    let url: URL
    var width: CGFloat = 68
    var height: CGFloat = 46
    var progress: Double = 0
    var watched = false
    @State private var img: UIImage?

    var body: some View {
        ZStack {
            Color(white: 0.15)
            if let img = img {
                Image(uiImage: img).resizable().scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
            } else {
                Image(systemName: "play.fill").foregroundStyle(.secondary)
            }
            if watched {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color(red: 0.30, green: 0.55, blue: 1.0))
                            .background(Color.black.opacity(0.65), in: Circle())
                            .padding(4)
                    }
                    Spacer()
                }
            } else if progress > 0.02 {
                VStack {
                    Spacer()
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.black.opacity(0.5))
                            Rectangle().fill(Color(red: 0.30, green: 0.55, blue: 1.0))
                                .frame(width: geo.size.width * CGFloat(min(max(progress, 0), 1)))
                        }
                    }
                    .frame(height: 3)
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: url) { img = await Thumbs.load(for: url) }
    }
}

struct ActiveRow: View {
    @EnvironmentObject var dm: DownloadManager
    let item: DownloadItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if item.toVault {
                    Image(systemName: "lock.shield.fill")
                        .font(.caption)
                        .foregroundStyle(Color(red: 0.42, green: 0.64, blue: 1.0))
                }
                Text(item.name).font(.headline).lineLimit(1)
                Spacer()
                if item.kind != .hlsDirect && !item.failed {
                    Button { dm.togglePause(item.id) } label: {
                        Image(systemName: item.paused ? "play.circle.fill" : "pause.circle.fill")
                    }.buttonStyle(.borderless)
                }
                Button { dm.cancel(item.id) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
            }
            if item.failed {
                Text("Download failed").font(.caption).foregroundStyle(.red)
            } else {
                ProgressView(value: item.progress)
                Text(item.paused ? "Paused" : "\(Int(item.progress * 100))%\(item.kind == .file ? "" : " · stream")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct LibraryRow: View {
    @EnvironmentObject var player: PlayerCoordinator
    let entry: LibraryEntry
    let playlist: [LibraryEntry]

    private var info: PlaybackInfo { PlaybackTracker.info(for: entry.playURL) }

    private var subtitle: String {
        let base: String
        if entry.fileURL == nil {
            base = "Offline stream"
        } else {
            base = ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file)
        }
        if info.watched { return "\(base) · Watched" }
        if info.isInProgress { return "\(base) · \(fmtTime(info.position))" }
        return base
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                ThumbView(url: entry.playURL, progress: info.fraction, watched: info.watched)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).lineLimit(2)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture {
                let q = playlist.map { QueueEntry(url: $0.playURL, title: $0.name) }
                let idx = playlist.firstIndex { $0.id == entry.id } ?? 0
                player.open(url: entry.playURL, title: entry.name, queue: q, index: idx)
            }

            if let f = entry.fileURL, !entry.isVault {
                ShareLink(item: f) { Image(systemName: "square.and.arrow.up") }
                    .buttonStyle(.borderless)
            }
        }
    }
}

struct LibraryGridCard: View {
    @EnvironmentObject var player: PlayerCoordinator
    let entry: LibraryEntry
    let playlist: [LibraryEntry]

    private var info: PlaybackInfo { PlaybackTracker.info(for: entry.playURL) }

    private var sizeLabel: String {
        entry.fileURL == nil
            ? "Stream"
            : ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file)
    }

    var body: some View {
        Button {
            let q = playlist.map { QueueEntry(url: $0.playURL, title: $0.name) }
            let idx = playlist.firstIndex { $0.id == entry.id } ?? 0
            player.open(url: entry.playURL, title: entry.name, queue: q, index: idx)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { geo in
                    ThumbView(url: entry.playURL, width: geo.size.width, height: 94,
                              progress: info.fraction, watched: info.watched)
                }
                .frame(height: 94)
                Text(entry.name)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                Text(info.watched ? "\(sizeLabel) · Watched" : sizeLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }
}

struct HLSQualityPickerSheet: View {
    let prompt: HLSQualityPrompt
    @EnvironmentObject var dm: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @State private var saveInVault: Bool

    init(prompt: HLSQualityPrompt) {
        self.prompt = prompt
        _saveInVault = State(initialValue: prompt.toVault)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $saveInVault) {
                        Label("Save in Private Vault", systemImage: "lock.shield")
                    }
                }
                Section("Select Quality") {
                    Button {
                        dm.startHLS(url: prompt.url, headers: prompt.headers,
                                    title: prompt.title, preferredBandwidth: nil,
                                    qualityTag: prompt.variants.first?.shortLabel,
                                    toVault: saveInVault)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Best Available (Auto)").font(.headline)
                                if let top = prompt.variants.first {
                                    Text(top.detailLabel).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "sparkles")
                        }
                    }
                    ForEach(prompt.variants) { v in
                        Button {
                            dm.startHLS(url: prompt.url, headers: prompt.headers,
                                        title: prompt.title, preferredBandwidth: v.bandwidth,
                                        qualityTag: v.shortLabel, toVault: saveInVault)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(v.shortLabel).font(.body.weight(.semibold))
                                    Text(v.detailLabel).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.down.circle")
                            }
                        }
                    }
                }
            }
            .navigationTitle(prompt.title ?? "Stream Quality")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct MoveSheet: View {
    let entry: LibraryEntry
    @EnvironmentObject var dm: DownloadManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button { dm.move(entry, to: nil); dismiss() } label: { Label("Library", systemImage: "tray") }
                Button { dm.setVault(true, for: entry); dismiss() } label: {
                    Label("Private Vault", systemImage: "lock.shield")
                }
                ForEach(dm.allFolders(), id: \.self) { f in
                    Button { dm.move(entry, to: f); dismiss() } label: {
                        Label(f.lastPathComponent, systemImage: "folder")
                    }
                }
            }
            .navigationTitle("Move to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

/// Play any direct video link (.mp4, .m3u8, ...) without downloading it.
struct OpenURLSheet: View {
    @EnvironmentObject var player: PlayerCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var invalid = false
    @AppStorage("recentStreams") private var recentRaw = ""

    private var recents: [String] { recentRaw.split(separator: "\n").map(String.init) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/video.mp4", text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit { play(text) }
                    Button("Paste from clipboard") {
                        if let s = UIPasteboard.general.string { text = s }
                    }
                    Button("Play") { play(text) }
                        .buttonStyle(.borderedProminent)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text(invalid ? "Enter a valid http or https link." :
                            "Works with direct video links such as .mp4, .mov and .m3u8. Page links (like a watch page) won't play.")
                }
                if !recents.isEmpty {
                    Section("Recent") {
                        ForEach(recents, id: \.self) { r in
                            Button { play(r) } label: { Text(r).lineLimit(1) }
                        }
                        Button("Clear history", role: .destructive) { recentRaw = "" }
                    }
                }
            }
            .navigationTitle("Play from URL")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func play(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else {
            invalid = true
            return
        }
        var list = recents.filter { $0 != s }
        list.insert(s, at: 0)
        recentRaw = list.prefix(10).joined(separator: "\n")
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            player.open(url: url, headers: ["User-Agent": appUserAgent])
        }
    }
}
