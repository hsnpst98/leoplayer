import SwiftUI

final class AppDelegate: NSObject, UIApplicationDelegate {
    // The app stays in portrait; the player changes this lock to match the video.
    static var orientationLock: UIInterfaceOrientationMask = .portrait
    static var bgCompletions: [String: () -> Void] = [:]

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        AppDelegate.bgCompletions[identifier] = completionHandler
    }
}

@main
struct GrabVidApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var downloads = DownloadManager()
    @StateObject private var player = PlayerCoordinator()
    @StateObject private var lock = AppLock()

    init() {
        UserDefaults.standard.register(defaults: [
            "holdSpeed": 2.0,
            "skipSeconds": 5,
            "jogSens": 0.5,
            "framePreview": true,
            "resumePlayback": true,
            "autoHide": true,
            "adBlock": true,
            "faceIDLock": false,
            "subtitleSize": 17.0,
            "subtitleBox": true,
            "libraryGrid": false,
            "librarySort": "Newest"
        ])
        AdBlocker.shared.prepare()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(downloads)
                .environmentObject(player)
                .environmentObject(lock)
                .preferredColorScheme(.dark)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var player: PlayerCoordinator
    @EnvironmentObject var lock: AppLock
    @Environment(\.scenePhase) private var phase

    private var rootQualityBinding: Binding<HLSQualityPrompt?> {
        Binding(
            get: { player.source == nil ? downloads.pendingQualityPrompt : nil },
            set: { downloads.pendingQualityPrompt = $0 }
        )
    }

    var body: some View {
        TabView {
            BrowserView()
                .tabItem { Label("Browse", systemImage: "globe") }
            DownloadsView()
                .tabItem { Label("Library", systemImage: "arrow.down.circle") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(Color(red: 0.42, green: 0.64, blue: 1.0))
        .sheet(item: rootQualityBinding) { prompt in
            HLSQualityPickerSheet(prompt: prompt)
                .environmentObject(downloads)
                .preferredColorScheme(.dark)
        }
        .fullScreenCover(item: $player.source) { src in
            PlayerView(source: src) {
                player.source = nil
                downloads.refreshLibrary()
            }
            .environmentObject(downloads)
            .preferredColorScheme(.dark)
        }
        .overlay {
            if lock.locked { LockScreen() }
        }
        .onChange(of: phase) { p in
            if p == .background {
                lock.didBackground()
            } else if p == .active, lock.lockOnReturn() {
                player.source = nil
                lock.unlock()
            }
        }
    }
}

struct LockScreen: View {
    @EnvironmentObject var lock: AppLock

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 20) {
                Image(systemName: "lock.fill").font(.system(size: 44))
                Text("GrabVid is locked").font(.headline)
                Button("Unlock") { lock.unlock() }.buttonStyle(.borderedProminent)
            }
        }
    }
}
