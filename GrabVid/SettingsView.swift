import SwiftUI
import WebKit

struct SettingsView: View {
    @EnvironmentObject var dm: DownloadManager
    @AppStorage("saveToPhotos") private var saveToPhotos = false
    @AppStorage("wifiOnly") private var wifiOnly = false
    @AppStorage("holdSpeed") private var holdSpeed = 2.0
    @AppStorage("skipSeconds") private var skipSeconds = 5
    @AppStorage("jogSens") private var jogSens = 0.5
    @AppStorage("framePreview") private var framePreview = true
    @AppStorage("resumePlayback") private var resumePlayback = true
    @AppStorage("autoHide") private var autoHide = true
    @AppStorage("subtitleSize") private var subtitleSize = 17.0
    @AppStorage("subtitleBox") private var subtitleBox = true
    @AppStorage("adBlock") private var adBlock = true
    @AppStorage("faceIDLock") private var faceIDLock = false
    @State private var cleared = false
    @State private var clearedWatch = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Downloads") {
                    Toggle("Also save to Photos", isOn: $saveToPhotos)
                    Toggle("Wi-Fi only", isOn: $wifiOnly)
                    Text("Files are kept in the Files app under On My iPhone > GrabVid. Private Vault videos stay hidden from the Files app.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Picker("Hold speed", selection: $holdSpeed) {
                        Text("1.5x").tag(1.5)
                        Text("2x").tag(2.0)
                        Text("3x").tag(3.0)
                        Text("4x").tag(4.0)
                    }.pickerStyle(.segmented)
                } header: { Text("Press and hold") } footer: {
                    Text("Speed while you hold your finger on the video.")
                }
                Section {
                    Picker("Skip", selection: $skipSeconds) {
                        Text("3 s").tag(3)
                        Text("5 s").tag(5)
                        Text("7 s").tag(7)
                        Text("10 s").tag(10)
                    }.pickerStyle(.segmented)
                } header: { Text("Double tap") } footer: {
                    Text("Double tap the right side to skip forward, the left side to skip back.")
                }
                Section {
                    Slider(value: $jogSens, in: 0...1)
                    HStack { Text("Fine"); Spacer(); Text("Fast") }
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("Swipe scrub sensitivity") }
                Section("Player & Subtitles") {
                    Toggle("Frame preview on timeline", isOn: $framePreview)
                    Toggle("Resume where I left off", isOn: $resumePlayback)
                    Toggle("Auto-hide controls", isOn: $autoHide)
                    Picker("Subtitle size", selection: $subtitleSize) {
                        Text("Small").tag(14.0)
                        Text("Medium").tag(17.0)
                        Text("Large").tag(21.0)
                        Text("XL").tag(25.0)
                    }
                    Toggle("Subtitle dark background", isOn: $subtitleBox)
                    Button("Clear Continue Watching progress") {
                        UserDefaults.standard.removeObject(forKey: "resumePositions")
                        UserDefaults.standard.removeObject(forKey: "watchedVideos")
                        dm.refreshLibrary()
                        clearedWatch = true
                    }
                }
                Section {
                    Toggle("Block ads and popups", isOn: $adBlock)
                    Button("Clear browsing data") {
                        WKWebsiteDataStore.default().removeData(
                            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                            modifiedSince: .distantPast) { cleared = true }
                    }
                } header: { Text("Browser") } footer: {
                    Text("Private tabs automatically isolate cookies and never save history.")
                }
                Section("Privacy") {
                    Toggle("Require Face ID on App Launch", isOn: $faceIDLock)
                }
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2")
                    Text("Download only content you have the right to save. DRM-protected video is not supported.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .alert("Browsing data cleared", isPresented: $cleared) {
                Button("OK", role: .cancel) {}
            }
            .alert("Watch progress cleared", isPresented: $clearedWatch) {
                Button("OK", role: .cancel) {}
            }
        }
    }
}
