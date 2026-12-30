import AVFoundation
import AVKit
import Combine
import MediaPlayer
import UIKit

enum VideoAspectMode: String, CaseIterable {
    case fit = "Fit"
    case fill = "Fill (Crop)"
    case stretch = "Stretch"

    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .stretch: return .resize
        }
    }

    var symbol: String {
        switch self {
        case .fit: return "arrow.down.right.and.arrow.up.left"
        case .fill: return "arrow.up.left.and.arrow.down.right"
        case .stretch: return "rectangle.arrowtriangle.2.outward"
        }
    }
}

struct QueueEntry {
    let url: URL
    let title: String
}

struct PlayerSource: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    var headers: [String: String] = [:]
    var queue: [QueueEntry] = []
    var queueIndex = 0
}

final class PlayerCoordinator: ObservableObject {
    @Published var source: PlayerSource?

    func open(url: URL, title: String? = nil, headers: [String: String] = [:],
              queue: [QueueEntry] = [], index: Int = 0) {
        let t = (title?.isEmpty == false ? title : nil)
            ?? (url.lastPathComponent.isEmpty ? (url.host ?? "Video") : url.lastPathComponent)
        source = PlayerSource(url: url, title: t, headers: headers, queue: queue, queueIndex: index)
    }
}

struct Feedback: Equatable {
    let text: String
    let right: Bool
}

func fmtTime(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "0:00" }
    let t = Int(s)
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

final class PlayerModel: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    let player = AVPlayer()
    weak var layer: AVPlayerLayer?
    var pip: AVPictureInPictureController?

    private var asset: AVURLAsset!
    private var generator: AVAssetImageGenerator!
    private var resumeKey = ""
    private var timeObserver: Any?
    private var sleepTimer: Timer?
    private var bag = Set<AnyCancellable>()
    private var itemBag = Set<AnyCancellable>()
    private var seeking = false
    private var pending: Double?
    private var didResume = false
    private var tornDown = false
    private var pipStarting = false
    private var tickCount = 0
    private var holdWasPlaying = false
    private var jogWasPlaying = false
    private var scrubWasPlaying = false
    private var scrubLastX: CGFloat = 0
    private var lastNonZeroVolume: Float = 1.0
    private var noticeToken = 0
    private var cues: [Cue] = []
    private var audioGroup: AVMediaSelectionGroup?
    private var legibleGroup: AVMediaSelectionGroup?
    private var remoteTokens: [(MPRemoteCommand, Any)] = []
    private var notifTokens: [NSObjectProtocol] = []
    private var queue: [QueueEntry] = []

    @Published var title = ""
    @Published var queueIndex = 0
    @Published var current: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying = false
    @Published var ended = false
    @Published var rate: Float = 1
    @Published var volume: Float = 1
    @Published var isMuted = false
    @Published var aspectMode: VideoAspectMode = .fit
    @Published var isLooping = false
    @Published var sleepRemaining: Int?
    @Published var sleepAtEnd = false
    @Published var subtitleDelay: Double = 0
    @Published var isLandscapeVideo: Bool?
    @Published var holding = false
    @Published var holdText = "2x"
    @Published var jogging = false
    @Published var feedback: Feedback?
    @Published var notice: String?
    @Published var scrubbing = false
    @Published var scrubTime: Double = 0
    @Published var scrubLabel = ""
    @Published var thumb: UIImage?
    @Published var failed = false
    @Published var subtitleText: String?
    @Published var externalSubName: String?
    @Published var audioOptions: [AVMediaSelectionOption] = []
    @Published var subtitleOptions: [AVMediaSelectionOption] = []
    @Published var selectedAudio: AVMediaSelectionOption?
    @Published var selectedSubtitle: AVMediaSelectionOption?

    var hasNext: Bool { queueIndex + 1 < queue.count }
    var hasPrev: Bool { queueIndex > 0 }
    var subtitlesOff: Bool { selectedSubtitle == nil && externalSubName == nil }
    var pipSupported: Bool { pip != nil }
    var hasActiveSleepTimer: Bool { sleepAtEnd || sleepRemaining != nil }
    var sleepBadgeText: String? {
        if sleepAtEnd { return "End" }
        guard let r = sleepRemaining else { return nil }
        let m = (r + 59) / 60
        return r < 60 ? "\(r)s" : "\(m)m"
    }

    private(set) var currentURL: URL
    private(set) var currentHeaders: [String: String] = [:]
    var isOfflineHLSPackage: Bool {
        currentURL.isFileURL && ((try? currentURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true)
    }

    init(source: PlayerSource) {
        self.currentURL = source.url
        self.currentHeaders = source.headers
        super.init()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        queue = source.queue
        queueIndex = source.queueIndex
        observePlayer()
        setupRemote()
        observeAppState()
        load(source)
    }

    // MARK: loading

    private func load(_ s: PlayerSource) {
        if asset != nil { saveResume() }
        itemBag.removeAll()
        currentURL = s.url
        currentHeaders = s.headers
        title = s.title
        var opts: [String: Any] = [:]
        if !s.headers.isEmpty { opts["AVURLAssetHTTPHeaderFieldsKey"] = s.headers }
        asset = AVURLAsset(url: s.url, options: opts)
        let item = AVPlayerItem(asset: asset)
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        resumeKey = PlaybackTracker.key(for: s.url)
        didResume = false
        failed = false
        duration = 0
        current = 0
        ended = false
        thumb = nil
        cues = []
        subtitleText = nil
        subtitleDelay = 0
        externalSubName = nil
        audioOptions = []
        subtitleOptions = []
        selectedAudio = nil
        selectedSubtitle = nil
        observeItem(item)
        player.replaceCurrentItem(with: item)
        player.defaultRate = rate
        loadSelectionGroups()
        loadSidecarSubtitles(s.url)
        player.play()
        updateNowPlaying()
    }

    func next() {
        guard hasNext else { return }
        queueIndex += 1
        let e = queue[queueIndex]
        load(PlayerSource(url: e.url, title: e.title, headers: [:], queue: queue, queueIndex: queueIndex))
    }

    func previous() {
        if current > 3 || !hasPrev { seek(0); return }
        queueIndex -= 1
        let e = queue[queueIndex]
        load(PlayerSource(url: e.url, title: e.title, headers: [:], queue: queue, queueIndex: queueIndex))
    }

    // MARK: observers

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] t in self?.tick(t) }
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] s in
                self?.isPlaying = (s != .paused)
                self?.updateNowPlaying()
            }
            .store(in: &bag)
    }

    private func observeItem(_ item: AVPlayerItem) {
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] s in if s == .failed { self?.failed = true } }
            .store(in: &itemBag)
        item.publisher(for: \.duration)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] d in
                guard let self = self, d.seconds.isFinite, d.seconds > 0 else { return }
                self.duration = d.seconds
                self.resumeIfNeeded()
                self.updateNowPlaying()
            }
            .store(in: &itemBag)
        item.publisher(for: \.presentationSize)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] size in
                guard let self = self, size.width > 0, size.height > 0 else { return }
                self.isLandscapeVideo = size.width >= size.height
            }
            .store(in: &itemBag)
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                PlaybackTracker.markCompleted(url: self.currentURL, duration: self.duration)
                if self.sleepAtEnd {
                    self.sleepAtEnd = false
                    self.ended = true
                    self.flashNotice("Sleep timer ended")
                } else if self.isLooping {
                    self.seek(0)
                    self.player.play()
                } else if self.hasNext {
                    self.next()
                } else {
                    self.ended = true
                }
            }
            .store(in: &itemBag)
    }

    private func tick(_ t: CMTime) {
        let sec = t.seconds.isFinite ? t.seconds : 0
        if !scrubbing, !seeking, pending == nil { current = sec }
        refreshExternalSubtitle(at: sec)
        tickCount += 1
        if tickCount % 4 == 0 { updateNowPlaying() }
    }

    private func refreshExternalSubtitle(at sec: Double) {
        guard !cues.isEmpty else { return }
        let matching = cues.filter { ($0.start + subtitleDelay) <= sec && sec <= ($0.end + subtitleDelay) }.map(\.text)
        let txt = matching.isEmpty ? nil : matching.joined(separator: "\n")
        if txt != subtitleText { subtitleText = txt }
    }

    private func observeAppState() {
        let nc = NotificationCenter.default
        notifTokens.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                          object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.saveResume()
            // Allow automatic PiP a brief moment to start before detaching the layer for background audio.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self = self,
                      !self.tornDown,
                      UIApplication.shared.applicationState == .background,
                      !self.pipStarting,
                      !(self.pip?.isPictureInPictureActive ?? false) else { return }
                self.layer?.player = nil
            }
        })
        notifTokens.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                          object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.layer?.player = self.player
        })
    }

    // MARK: PiP delegate

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        pipStarting = true
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        pipStarting = false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        pipStarting = false
        if UIApplication.shared.applicationState == .background {
            layer?.player = nil
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        pipStarting = false
        if UIApplication.shared.applicationState == .background {
            layer?.player = nil
        } else {
            layer?.player = player
        }
    }

    // MARK: lock screen / Control Center

    private func updateNowPlaying() {
        guard !tornDown else { return }
        let activeRate: Double
        if !isPlaying {
            activeRate = 0.0
        } else if holding {
            activeRate = UserDefaults.standard.double(forKey: "holdSpeed")
        } else {
            activeRate = Double(rate)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: current,
            MPNowPlayingInfoPropertyPlaybackRate: activeRate
        ]
    }

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        let skipS = NSNumber(value: max(1, UserDefaults.standard.integer(forKey: "skipSeconds")))
        c.skipForwardCommand.preferredIntervals = [skipS]
        c.skipBackwardCommand.preferredIntervals = [skipS]
        func add(_ cmd: MPRemoteCommand, _ action: @escaping (MPRemoteCommandEvent) -> Void) {
            let token = cmd.addTarget { e in
                DispatchQueue.main.async { action(e) }
                return .success
            }
            remoteTokens.append((cmd, token))
        }
        add(c.playCommand) { [weak self] _ in self?.player.play() }
        add(c.pauseCommand) { [weak self] _ in self?.player.pause() }
        add(c.togglePlayPauseCommand) { [weak self] _ in self?.togglePlay() }
        add(c.skipForwardCommand) { [weak self] _ in self?.skip(true) }
        add(c.skipBackwardCommand) { [weak self] _ in self?.skip(false) }
        add(c.changePlaybackPositionCommand) { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { self?.seek(e.positionTime) }
        }
    }

    // MARK: resume

    private func resumeIfNeeded() {
        guard !didResume, duration > 0 else { return }
        didResume = true
        guard UserDefaults.standard.bool(forKey: "resumePlayback") else { return }
        let saved = (UserDefaults.standard.dictionary(forKey: "resumePositions") as? [String: Double])?[resumeKey] ?? 0
        if saved > 5, saved < duration - 10 { seek(saved) }
    }

    func saveResume() {
        PlaybackTracker.saveProgress(url: currentURL, current: current, duration: duration)
    }

    func teardown() {
        guard !tornDown else { return }
        saveResume()
        tornDown = true
        sleepTimer?.invalidate()
        sleepTimer = nil
        player.pause()
        generator.cancelAllCGImageGeneration()
        if let o = timeObserver { player.removeTimeObserver(o); timeObserver = nil }
        remoteTokens.forEach { $0.0.removeTarget($0.1) }
        remoteTokens = []
        notifTokens.forEach { NotificationCenter.default.removeObserver($0) }
        notifTokens = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        pip?.stopPictureInPicture()
    }

    // MARK: basic controls, aspect ratio, loop, sleep timer

    func togglePlay() {
        if isPlaying {
            player.pause()
        } else {
            if duration > 0, current >= duration - 0.5 { seek(0) }
            ended = false
            player.play()
        }
    }

    func setSpeed(_ r: Float) {
        rate = r
        player.defaultRate = r
        if isPlaying { player.rate = r }
    }

    func setAspectMode(_ mode: VideoAspectMode) {
        guard aspectMode != mode else { return }
        aspectMode = mode
        layer?.videoGravity = mode.gravity
        flashNotice("Aspect: \(mode.rawValue)")
    }

    func cycleAspectMode() {
        let all = VideoAspectMode.allCases
        let nextIdx = ((all.firstIndex(of: aspectMode) ?? 0) + 1) % all.count
        setAspectMode(all[nextIdx])
    }

    func toggleLoop() {
        isLooping.toggle()
        flashNotice(isLooping ? "Repeat One: On" : "Repeat: Off")
    }

    func setSleepTimer(minutes: Int?, stopAtEnd: Bool = false) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        if stopAtEnd {
            sleepAtEnd = true
            sleepRemaining = nil
            flashNotice("Sleep timer: End of video")
            return
        }
        sleepAtEnd = false
        guard let min = minutes, min > 0 else {
            sleepRemaining = nil
            flashNotice("Sleep timer off")
            return
        }
        sleepRemaining = min * 60
        flashNotice("Sleep timer: \(min) min")
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self = self, !self.tornDown else { timer.invalidate(); return }
            guard let rem = self.sleepRemaining else { timer.invalidate(); return }
            if rem <= 1 {
                self.sleepRemaining = nil
                timer.invalidate()
                self.sleepTimer = nil
                self.player.pause()
                self.flashNotice("Sleep timer paused video")
            } else {
                self.sleepRemaining = rem - 1
            }
        }
        RunLoop.main.add(t, forMode: .common)
        sleepTimer = t
    }

    func adjustSubtitleDelay(_ delta: Double) {
        subtitleDelay = ((subtitleDelay + delta) * 10).rounded() / 10
        refreshExternalSubtitle(at: current)
        flashNotice(String(format: "Subtitle sync: %+.1f s", subtitleDelay))
    }

    func resetSubtitleDelay() {
        subtitleDelay = 0
        refreshExternalSubtitle(at: current)
        flashNotice("Subtitle sync: 0.0 s")
    }

    func seek(_ t: Double) {
        let upper = duration > 0 ? duration : max(t, 0)
        let target = min(max(t, 0), upper)
        current = target
        pending = target
        refreshExternalSubtitle(at: target)
        drain()
    }

    private func drain() {
        guard !seeking, let t = pending else { return }
        pending = nil
        seeking = true
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                self?.seeking = false
                self?.drain()
            }
        }
    }

    func startPiP() { pip?.startPictureInPicture() }

    func notify(_ t: String) { flashNotice(t) }

    private func flashNotice(_ t: String) {
        notice = t
        noticeToken += 1
        let tok = noticeToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.noticeToken == tok { self?.notice = nil }
        }
    }

    // MARK: gestures

    func skip(_ forward: Bool) {
        let s = Double(max(1, UserDefaults.standard.integer(forKey: "skipSeconds")))
        seek(current + (forward ? s : -s))
        let f = Feedback(text: (forward ? "+" : "-") + "\(Int(s)) s", right: forward)
        feedback = f
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            if self?.feedback == f { self?.feedback = nil }
        }
    }

    func hold(_ on: Bool) {
        if on {
            holdWasPlaying = isPlaying
            let s = UserDefaults.standard.double(forKey: "holdSpeed")
            holdText = String(format: "%g", s) + "x"
            holding = true
            player.rate = Float(s)
        } else {
            holding = false
            if holdWasPlaying { player.rate = rate } else { player.pause() }
        }
    }

    func panBegan() {
        jogWasPlaying = isPlaying
        player.pause()
        jogging = true
    }

    func panDelta(_ dx: Double) {
        let sens = UserDefaults.standard.double(forKey: "jogSens")
        seek(current + dx * (0.02 + sens * 0.28))
    }

    func panEnded() {
        jogging = false
        if jogWasPlaying { player.play() }
    }

    func setVolume(_ v: Float) {
        let clamped = min(max(v, 0), 1)
        volume = clamped
        isMuted = (clamped == 0)
        if clamped > 0 { lastNonZeroVolume = clamped }
        player.volume = clamped
        player.isMuted = isMuted
    }

    func toggleMute() {
        if isMuted || volume == 0 {
            let restore = lastNonZeroVolume > 0 ? lastNonZeroVolume : 1.0
            setVolume(restore)
        } else {
            lastNonZeroVolume = volume
            volume = 0
            isMuted = true
            player.volume = 0
            player.isMuted = true
        }
    }

    // MARK: timeline scrubbing (shows frames, does not play)

    func scrubChanged(x: CGFloat, startX: CGFloat, dy: CGFloat, width: CGFloat) {
        guard duration > 0, width > 0 else { return }
        let dist = abs(dy)
        let factor: Double
        let label: String
        if dist < 40 { factor = 1; label = "Scrub" }
        else if dist < 100 { factor = 0.25; label = "Fine" }
        else if dist < 160 { factor = 0.05; label = "Finer" }
        else { factor = 0.01; label = "Finest" }
        if !scrubbing {
            scrubbing = true
            scrubWasPlaying = isPlaying
            player.pause()
            scrubLastX = startX
            scrubTime = Double(min(max(startX / width, 0), 1)) * duration
        }
        scrubTime += Double((x - scrubLastX) / width) * duration * factor
        scrubTime = min(max(scrubTime, 0), duration)
        scrubLastX = x
        scrubLabel = label
        if UserDefaults.standard.bool(forKey: "framePreview") { requestThumb(scrubTime) }
    }

    func scrubEnded() {
        guard scrubbing else { return }
        scrubbing = false
        thumb = nil
        generator.cancelAllCGImageGeneration()
        seek(scrubTime)
        if scrubWasPlaying { player.play() }
    }

    private func requestThumb(_ t: Double) {
        generator.cancelAllCGImageGeneration()
        let tv = NSValue(time: CMTime(seconds: t, preferredTimescale: 600))
        generator.generateCGImagesAsynchronously(forTimes: [tv]) { [weak self] _, cg, _, result, _ in
            guard result == .succeeded, let cg = cg else { return }
            DispatchQueue.main.async { self?.thumb = UIImage(cgImage: cg) }
        }
    }

    // MARK: audio tracks and subtitles

    private func loadSelectionGroups() {
        let a = asset!
        Task {
            let ag = try? await a.loadMediaSelectionGroup(for: .audible)
            let lg = try? await a.loadMediaSelectionGroup(for: .legible)
            await MainActor.run {
                guard a === self.asset else { return }
                self.audioGroup = ag
                self.legibleGroup = lg
                self.audioOptions = ag?.options ?? []
                self.subtitleOptions = (lg?.options ?? []).filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
                if let sel = self.player.currentItem?.currentMediaSelection {
                    if let ag = ag {
                        self.selectedAudio = sel.selectedMediaOption(in: ag)
                    }
                    if let lg = lg {
                        if self.externalSubName != nil {
                            self.player.currentItem?.select(nil, in: lg)
                            self.selectedSubtitle = nil
                        } else if let curSub = sel.selectedMediaOption(in: lg),
                                  self.subtitleOptions.contains(curSub) {
                            self.selectedSubtitle = curSub
                        }
                    }
                }
            }
        }
    }

    func selectAudio(_ o: AVMediaSelectionOption) {
        guard let g = audioGroup else { return }
        player.currentItem?.select(o, in: g)
        selectedAudio = o
    }

    func selectSubtitle(_ o: AVMediaSelectionOption?) {
        externalSubName = nil
        cues = []
        subtitleText = nil
        if let g = legibleGroup { player.currentItem?.select(o, in: g) }
        selectedSubtitle = o
    }

    func loadSubtitleFile(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { flashNotice("Couldn't read the file"); return }
        applyExternal(SubtitleParser.parse(data: data), name: url.lastPathComponent)
    }

    private func loadSidecarSubtitles(_ videoURL: URL) {
        guard videoURL.isFileURL else { return }
        for ext in ["srt", "vtt"] {
            let sub = videoURL.deletingPathExtension().appendingPathExtension(ext)
            if let data = try? Data(contentsOf: sub) {
                applyExternal(SubtitleParser.parse(data: data), name: sub.lastPathComponent)
                return
            }
        }
    }

    private func applyExternal(_ c: [Cue], name: String) {
        guard !c.isEmpty else { flashNotice("Subtitle file not recognized"); return }
        cues = c
        externalSubName = name
        if let g = legibleGroup { player.currentItem?.select(nil, in: g) }
        selectedSubtitle = nil
        refreshExternalSubtitle(at: current)
    }
}
