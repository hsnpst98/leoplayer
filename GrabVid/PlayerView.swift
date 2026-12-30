import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

private let accent = Color(red: 0.30, green: 0.55, blue: 1.0)

func setOrientation(_ mask: UIInterfaceOrientationMask) {
    AppDelegate.orientationLock = mask
    guard let scene = UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene else { return }
    scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
}

// MARK: - Video surface with gestures

struct GestureHandlers {
    var tap: () -> Void
    var doubleTap: (Bool) -> Void
    var hold: (Bool) -> Void
    var hBegan: () -> Void
    var hDelta: (Double) -> Void
    var hEnded: () -> Void
    var pinchZoom: (Bool) -> Void
}

final class GestureView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct VideoSurface: UIViewRepresentable {
    let model: PlayerModel
    let aspectMode: VideoAspectMode
    let handlers: GestureHandlers

    func makeUIView(context: Context) -> GestureView {
        let v = GestureView()
        v.backgroundColor = .black
        v.clipsToBounds = true
        v.playerLayer.player = model.player
        v.playerLayer.videoGravity = aspectMode.gravity
        model.layer = v.playerLayer
        if AVPictureInPictureController.isPictureInPictureSupported() {
            let p = AVPictureInPictureController(playerLayer: v.playerLayer)
            p?.canStartPictureInPictureAutomaticallyFromInline = true
            p?.delegate = model
            model.pip = p
        }
        context.coordinator.attach(to: v)
        return v
    }

    func updateUIView(_ v: GestureView, context: Context) {
        context.coordinator.handlers = handlers
        if v.playerLayer.videoGravity != aspectMode.gravity {
            v.playerLayer.videoGravity = aspectMode.gravity
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(handlers) }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var handlers: GestureHandlers
        private var didFirePinch = false

        init(_ h: GestureHandlers) { handlers = h }

        func attach(to v: UIView) {
            let dbl = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
            dbl.numberOfTapsRequired = 2
            let one = UITapGestureRecognizer(target: self, action: #selector(singleTap(_:)))
            one.require(toFail: dbl)
            let lp = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
            lp.minimumPressDuration = 0.35
            let hpan = UIPanGestureRecognizer(target: self, action: #selector(hPan(_:)))
            hpan.delegate = self
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch(_:)))
            let all: [UIGestureRecognizer] = [dbl, one, lp, hpan, pinch]
            all.forEach { v.addGestureRecognizer($0) }
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            if let p = g as? UIPanGestureRecognizer {
                let v = p.velocity(in: p.view)
                return abs(v.x) > abs(v.y)
            }
            return true
        }

        @objc func singleTap(_ g: UITapGestureRecognizer) { handlers.tap() }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            let x = g.location(in: g.view).x
            handlers.doubleTap(x > (g.view?.bounds.midX ?? 0))
        }

        @objc func longPress(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began: handlers.hold(true)
            case .ended, .cancelled, .failed: handlers.hold(false)
            default: break
            }
        }

        @objc func hPan(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began:
                handlers.hBegan()
            case .changed:
                let t = g.translation(in: g.view)
                g.setTranslation(.zero, in: g.view)
                handlers.hDelta(Double(t.x))
            case .ended, .cancelled, .failed:
                handlers.hEnded()
            default: break
            }
        }

        @objc func onPinch(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began:
                didFirePinch = false
            case .changed:
                guard !didFirePinch else { return }
                if g.scale > 1.16 {
                    didFirePinch = true
                    handlers.pinchZoom(true)
                } else if g.scale < 0.85 {
                    didFirePinch = true
                    handlers.pinchZoom(false)
                }
            default:
                didFirePinch = false
            }
        }
    }
}

struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = UIColor(red: 0.30, green: 0.55, blue: 1.0, alpha: 1)
        v.prioritizesVideoDevices = true
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

// MARK: - Timeline

struct TimelineBar: View {
    @ObservedObject var m: PlayerModel

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let t = m.scrubbing ? m.scrubTime : m.current
            let frac = m.duration > 0 ? min(max(t / m.duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2)).frame(height: 6)
                Capsule().fill(accent).frame(width: w * CGFloat(frac), height: 6)
                Circle().fill(Color.white)
                    .frame(width: m.scrubbing ? 26 : 20, height: m.scrubbing ? 26 : 20)
                    .offset(x: w * CGFloat(frac) - (m.scrubbing ? 13 : 10))
            }
            .frame(height: 44)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        m.scrubChanged(x: v.location.x, startX: v.startLocation.x,
                                       dy: v.translation.height, width: w)
                    }
                    .onEnded { _ in m.scrubEnded() }
            )
        }
        .frame(height: 44)
    }
}

// MARK: - Player

struct PlayerView: View {
    @StateObject private var m: PlayerModel
    @EnvironmentObject var dm: DownloadManager
    @AppStorage("subtitleSize") private var subtitleSize: Double = 17.0
    @AppStorage("subtitleBox") private var subtitleBox = true
    @State private var showControls = true
    @State private var showVolume = false
    @State private var showSubSettings = false
    @State private var isLocked = false
    @State private var showUnlockPill = false
    @State private var unlockToken = 0
    @State private var landscape = false
    @State private var showSubPicker = false
    @State private var hideToken = 0
    @State private var didClose = false
    @Environment(\.verticalSizeClass) private var vsc
    private let onClose: () -> Void

    init(source: PlayerSource, onClose: @escaping () -> Void) {
        _m = StateObject(wrappedValue: PlayerModel(source: source))
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            if showControls && !isLocked { topBar }
            videoArea
                .ignoresSafeArea(edges: .horizontal)
            if showControls && !isLocked { bottomBar }
        }
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea(edges: (showControls && !isLocked) ? Edge.Set() : Edge.Set.all)
        .statusBarHidden(!showControls || isLocked)
        .persistentSystemOverlays((showControls && !isLocked) ? .automatic : .hidden)
        .animation(.easeInOut(duration: 0.2), value: showControls)
        .animation(.easeInOut(duration: 0.18), value: isLocked)
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: showVolume)
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: showSubSettings)
        .onChange(of: m.isLandscapeVideo) { v in
            if let v = v {
                landscape = v
                setOrientation(v ? .landscape : .portrait)
            }
        }
        .onChange(of: showControls) { on in
            if on { scheduleHide() } else { showVolume = false; showSubSettings = false }
        }
        .onChange(of: m.isPlaying) { on in if on { scheduleHide() } }
        .onChange(of: m.scrubbing) { on in if !on { scheduleHide() } }
        .onChange(of: m.ended) { e in if e && !isLocked { showControls = true } }
        .onAppear { scheduleHide() }
        .onDisappear { cleanup() }
        .sheet(item: $dm.pendingQualityPrompt) { prompt in
            HLSQualityPickerSheet(prompt: prompt).environmentObject(dm)
        }
        .fileImporter(isPresented: $showSubPicker, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { m.loadSubtitleFile(url) }
        }
        .alert("Can't play this video", isPresented: $m.failed) {
            Button("OK", role: .cancel) { close() }
        } message: {
            Text("The link may not be a direct video, or the site blocked it.")
        }
    }

    private func cleanup() {
        guard !didClose else { return }
        didClose = true
        m.teardown()
        setOrientation(.portrait)
    }

    private func close() {
        cleanup()
        onClose()
    }

    private func rotate() {
        landscape.toggle()
        setOrientation(landscape ? .landscape : .portrait)
    }

    private func engageLock() {
        showVolume = false
        showSubSettings = false
        isLocked = true
        showControls = false
        flashUnlockPill()
    }

    private func flashUnlockPill() {
        showUnlockPill = true
        unlockToken += 1
        let tok = unlockToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if tok == unlockToken { showUnlockPill = false }
        }
    }

    private func shareVideo() {
        showVolume = false
        showSubSettings = false
        scheduleHide()
        if m.isOfflineHLSPackage {
            m.notify("Offline stream is already saved in Library")
            return
        }
        let url = m.currentURL
        if url.isFileURL {
            presentShareSheet(items: [url])
            return
        }
        let headers = m.currentHeaders
        let cleanTitle = cleanName(m.title)
        let isHLS = url.pathExtension.lowercased() == "m3u8"
        let dlAct = ClosureActivity(
            id: "grabvid.player.download",
            title: isHLS ? "Download Stream (Select Quality)" : "Download Video",
            systemImage: "arrow.down.circle"
        ) {
            if isHLS {
                dm.requestHLS(url: url, headers: headers, title: cleanTitle)
            } else {
                var name: String?
                if let t = cleanTitle {
                    let ext = url.pathExtension.lowercased()
                    name = ["mp4", "m4v", "mov", "webm"].contains(ext)
                        ? (t.lowercased().hasSuffix("." + ext) ? t : "\(t).\(ext)")
                        : "\(t).mp4"
                }
                dm.start(url: url, headers: headers, name: name)
                m.notify("Downloading to Library…")
            }
        }
        let vaultAct = ClosureActivity(
            id: "grabvid.player.vault",
            title: "Download to Private Vault",
            systemImage: "lock.shield"
        ) {
            if isHLS {
                dm.requestHLS(url: url, headers: headers, title: cleanTitle, toVault: true)
            } else {
                var name: String?
                if let t = cleanTitle {
                    let ext = url.pathExtension.lowercased()
                    name = ["mp4", "m4v", "mov", "webm"].contains(ext)
                        ? (t.lowercased().hasSuffix("." + ext) ? t : "\(t).\(ext)")
                        : "\(t).mp4"
                }
                dm.start(url: url, headers: headers, name: name, toVault: true)
                m.notify("Saving to Private Vault…")
            }
        }
        presentShareSheet(items: [url], activities: [dlAct, vaultAct])
    }

    private func scheduleHide() {
        guard UserDefaults.standard.bool(forKey: "autoHide") else { return }
        hideToken += 1
        let t = hideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if t == hideToken, m.isPlaying, !m.scrubbing, !showVolume, !showSubSettings, !isLocked, showControls {
                showControls = false
            }
        }
    }

    private var handlers: GestureHandlers {
        GestureHandlers(
            tap: {
                if isLocked {
                    if showUnlockPill {
                        showUnlockPill = false
                    } else {
                        flashUnlockPill()
                    }
                    return
                }
                if showVolume || showSubSettings {
                    showVolume = false
                    showSubSettings = false
                    scheduleHide()
                } else {
                    showControls.toggle()
                }
            },
            doubleTap: { right in
                guard !isLocked else { return }
                m.skip(right)
            },
            hold: { on in
                guard !isLocked else { return }
                m.hold(on)
            },
            hBegan: {
                guard !isLocked else { return }
                m.panBegan()
            },
            hDelta: { d in
                guard !isLocked else { return }
                m.panDelta(d)
            },
            hEnded: {
                guard !isLocked else { return }
                m.panEnded()
            },
            pinchZoom: { zoomIn in
                guard !isLocked else { return }
                m.setAspectMode(zoomIn ? .fill : .fit)
            })
    }

    // MARK: pieces

    private var topBar: some View {
        HStack(spacing: 6) {
            Button { close() } label: {
                Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
            }
            .frame(width: 38, height: 44)

            VStack(spacing: 1) {
                Text(m.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if m.isLooping || m.hasActiveSleepTimer || m.aspectMode != .fit {
                    HStack(spacing: 6) {
                        if m.aspectMode != .fit {
                            Text(m.aspectMode.rawValue)
                        }
                        if m.isLooping {
                            Label("Loop", systemImage: "repeat.1")
                        }
                        if let sb = m.sleepBadgeText {
                            Label(sb, systemImage: "moon.zzz.fill")
                        }
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(accent)
                }
            }
            .frame(maxWidth: .infinity)

            Button { engageLock() } label: {
                Image(systemName: "lock.open")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 13.5, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
            }
            .frame(width: 36, height: 44)

            AirPlayButton().frame(width: 34, height: 34)
                .frame(width: 36, height: 44)

            Button { shareVideo() } label: {
                Image(systemName: "square.and.arrow.up")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
            }
            .frame(width: 36, height: 44)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private var videoArea: some View {
        GeometryReader { geo in
            ZStack {
                VideoSurface(model: m, aspectMode: m.aspectMode, handlers: handlers)
                overlays(geo.size)

                if isLocked && showUnlockPill {
                    VStack {
                        Button {
                            isLocked = false
                            showUnlockPill = false
                            showControls = true
                            m.notify("Controls unlocked")
                            scheduleHide()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.fill").font(.system(size: 13, weight: .bold))
                                Text("Tap to Unlock").font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8))
                            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                        }
                        .padding(.top, 24)
                        Spacer()
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }

                if showControls && !isLocked && showVolume {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            volumePopover
                                .padding(.trailing, vsc == .compact ? 44 : 16)
                                .padding(.bottom, 10)
                        }
                    }
                    .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                }

                if showControls && !isLocked && showSubSettings {
                    VStack {
                        Spacer()
                        HStack {
                            subSettingsPopover
                                .padding(.leading, 16)
                                .padding(.bottom, 10)
                            Spacer()
                        }
                    }
                    .transition(.scale(scale: 0.9, anchor: .bottomLeading).combined(with: .opacity))
                }
            }
        }
    }

    private func badge(_ text: String, icon: String? = nil) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.system(size: 15, weight: .bold))
            if let icon = icon { Image(systemName: icon).font(.system(size: 13, weight: .bold)) }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Color.black.opacity(0.65), in: Capsule())
    }

    private func overlays(_ size: CGSize) -> some View {
        ZStack {
            VStack(spacing: 8) {
                if m.holding {
                    badge(m.holdText, icon: "forward.fill")
                } else if m.jogging {
                    badge(fmtTime(m.current))
                }
                if let n = m.notice { badge(n) }
                Spacer()
            }
            .padding(.top, isLocked ? 68 : 16)

            if let f = m.feedback {
                HStack {
                    if f.right { Spacer() }
                    badge(f.text).padding(.horizontal, 40)
                    if !f.right { Spacer() }
                }
            }
            if let s = m.subtitleText, !m.scrubbing {
                VStack {
                    Spacer()
                    Text(s)
                        .font(.system(size: CGFloat(subtitleSize), weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(subtitleBox ? 0 : 0.95), radius: 3, x: 0, y: 1)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(
                            Color.black.opacity(subtitleBox ? 0.58 : 0.0),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .padding(.bottom, 14).padding(.horizontal, 20)
                }
            }
            if m.scrubbing { thumbView(size) }
        }
        .allowsHitTesting(false)
    }

    private func thumbView(_ size: CGSize) -> some View {
        let frac = m.duration > 0 ? m.scrubTime / m.duration : 0
        let barW = max(size.width - 140, 1)
        let x = min(max(70 + CGFloat(frac) * barW, 90), size.width - 90)
        let maxH = min(160, size.height * 0.5)
        return VStack(spacing: 4) {
            if let img = m.thumb {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(maxWidth: 160, maxHeight: maxH)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white, lineWidth: 2))
            }
            Text("\(fmtTime(m.scrubTime)) · \(m.scrubLabel)")
                .font(.footnote.weight(.bold)).foregroundColor(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.black.opacity(0.65), in: Capsule())
        }
        .position(x: x, y: size.height - 20 - maxH / 2)
    }

    private func rateText(_ r: Double) -> String { String(format: "%g", r) + "x" }

    private var speedMenu: some View {
        Menu {
            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { r in
                Button(rateText(r)) { m.setSpeed(Float(r)); scheduleHide() }
            }
        } label: {
            Text(rateText(Double(m.rate))).font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .frame(minWidth: 42, minHeight: 32)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
        }
        .frame(minHeight: 40)
    }

    private var ccMenu: some View {
        Menu {
            Button((m.subtitlesOff ? "✓ " : "") + "Subtitles off") { m.selectSubtitle(nil) }
            ForEach(Array(m.subtitleOptions.enumerated()), id: \.offset) { _, o in
                Button((m.selectedSubtitle == o ? "✓ " : "") + o.displayName) { m.selectSubtitle(o) }
            }
            if let n = m.externalSubName { Button("✓ " + n) {} }
            Button { showSubPicker = true } label: {
                Label("Add subtitle file…", systemImage: "doc.badge.plus")
            }
            Divider()
            Button {
                showVolume = false
                showSubSettings.toggle()
                scheduleHide()
            } label: {
                Label("Subtitle Sync & Style…", systemImage: "slider.horizontal.3")
            }
            if m.audioOptions.count > 1 {
                Divider()
                ForEach(Array(m.audioOptions.enumerated()), id: \.offset) { _, o in
                    Button((m.selectedAudio == o ? "✓ " : "") + o.displayName) { m.selectAudio(o) }
                }
            }
        } label: {
            Image(systemName: m.subtitlesOff ? "captions.bubble" : "captions.bubble.fill")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(m.subtitlesOff ? .white : accent)
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(showSubSettings ? 0.35 : 0.16), lineWidth: 0.6))
        }
        .frame(width: 36, height: 40)
    }

    private var subSettingsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Subtitle Sync").font(.caption.weight(.semibold)).foregroundColor(.white.opacity(0.8))
                Spacer()
                Text(String(format: "%+.1f s", m.subtitleDelay))
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundColor(accent)
            }
            HStack(spacing: 6) {
                Button("-0.5s") { m.adjustSubtitleDelay(-0.5); scheduleHide() }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.white.opacity(0.14), in: Capsule())
                Button("Reset") { m.resetSubtitleDelay(); scheduleHide() }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.white.opacity(0.10), in: Capsule())
                Button("+0.5s") { m.adjustSubtitleDelay(0.5); scheduleHide() }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.white.opacity(0.14), in: Capsule())
            }
            Divider().background(Color.white.opacity(0.15))
            HStack(spacing: 6) {
                ForEach([(14.0, "S"), (17.0, "M"), (21.0, "L"), (25.0, "XL")], id: \.0) { sz, lbl in
                    Button(lbl) { subtitleSize = sz; scheduleHide() }
                        .font(.caption.weight(.bold))
                        .frame(width: 30, height: 26)
                        .background(subtitleSize == sz ? accent : Color.white.opacity(0.12), in: Capsule())
                        .foregroundColor(subtitleSize == sz ? .black : .white)
                }
                Spacer(minLength: 4)
                Button(subtitleBox ? "Box" : "Clean") {
                    subtitleBox.toggle()
                    scheduleHide()
                }
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Color.white.opacity(0.14), in: Capsule())
            }
        }
        .foregroundColor(.white)
        .frame(width: 215)
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.45), radius: 14, y: 4)
    }

    private var moreMenu: some View {
        Menu {
            Menu {
                ForEach(VideoAspectMode.allCases, id: \.rawValue) { mode in
                    Button {
                        m.setAspectMode(mode)
                        scheduleHide()
                    } label: {
                        Label((m.aspectMode == mode ? "✓ " : "") + mode.rawValue, systemImage: mode.symbol)
                    }
                }
            } label: {
                Label("Aspect Ratio (\(m.aspectMode.rawValue))", systemImage: m.aspectMode.symbol)
            }

            Button {
                m.toggleLoop()
                scheduleHide()
            } label: {
                Label(m.isLooping ? "Repeat One: On" : "Repeat Video", systemImage: m.isLooping ? "repeat.1.circle.fill" : "repeat")
            }

            Menu {
                Button((!m.hasActiveSleepTimer ? "✓ " : "") + "Off") { m.setSleepTimer(minutes: nil) }
                ForEach([15, 30, 45, 60], id: \.self) { mins in
                    Button("\(mins) minutes") { m.setSleepTimer(minutes: mins) }
                }
                Button((m.sleepAtEnd ? "✓ " : "") + "End of video") {
                    m.setSleepTimer(minutes: nil, stopAtEnd: true)
                }
            } label: {
                Label(m.sleepBadgeText.map { "Sleep Timer (\($0))" } ?? "Sleep Timer",
                      systemImage: m.hasActiveSleepTimer ? "moon.zzz.fill" : "moon.zzz")
            }

            Divider()
            if m.hasPrev {
                Button { m.previous() } label: { Label("Previous video", systemImage: "backward.end.fill") }
            }
            if m.hasNext {
                Button { m.next() } label: { Label("Next video", systemImage: "forward.end.fill") }
            }
            Button { rotate() } label: { Label("Rotate screen", systemImage: "rotate.right") }
            Button { engageLock() } label: { Label("Lock controls", systemImage: "lock.fill") }
        } label: {
            Image(systemName: "ellipsis")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor((m.isLooping || m.hasActiveSleepTimer || m.aspectMode != .fit) ? accent : .white)
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
        }
        .frame(width: 36, height: 40)
    }

    @ViewBuilder
    private var volumeSymbol: some View {
        if m.isMuted || m.volume == 0 {
            Image(systemName: "speaker.slash.fill")
                .symbolRenderingMode(.hierarchical)
        } else {
            Image(systemName: "speaker.wave.2.fill", variableValue: Double(m.volume))
                .symbolRenderingMode(.hierarchical)
        }
    }

    private var volumeButton: some View {
        Button {
            showSubSettings = false
            showVolume.toggle()
            scheduleHide()
        } label: {
            volumeSymbol
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(showVolume ? 0.35 : 0.16), lineWidth: 0.6))
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                m.toggleMute()
                scheduleHide()
            }
        )
        .frame(width: 36, height: 40)
    }

    private var pipButton: some View {
        Button {
            showVolume = false
            showSubSettings = false
            m.startPiP()
        } label: {
            Image(systemName: "pip.enter")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(.white.opacity(m.pipSupported ? 1.0 : 0.45))
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
        }
        .disabled(!m.pipSupported)
        .frame(width: 36, height: 40)
    }

    private var volumePopover: some View {
        HStack(spacing: 8) {
            Button { m.toggleMute(); scheduleHide() } label: {
                volumeSymbol
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 26, height: 26)
            }
            Slider(
                value: Binding(
                    get: { Double(m.volume) },
                    set: { m.setVolume(Float($0)); scheduleHide() }
                ),
                in: 0...1
            )
            .tint(.white)
            .frame(width: 104)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }

    private func skipButton(_ forward: Bool) -> some View {
        let s = max(1, UserDefaults.standard.integer(forKey: "skipSeconds"))
        return Button { m.skip(forward); scheduleHide() } label: {
            ZStack {
                Image(systemName: forward ? "arrow.clockwise" : "arrow.counterclockwise")
                    .font(.system(size: 28))
                Text("\(s)").font(.system(size: 10.5, weight: .bold))
            }
            .foregroundColor(.white)
            .frame(width: 40, height: 40)
        }
    }

    private var playButton: some View {
        Button { m.togglePlay(); scheduleHide() } label: {
            Image(systemName: m.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(Color(red: 0.02, green: 0.07, blue: 0.17))
                .frame(width: 44, height: 44)
                .background(accent, in: Circle())
        }
    }

    private var timeLabel: some View {
        Text(fmtTime(m.scrubbing ? m.scrubTime : m.current))
            .font(.caption.monospacedDigit()).foregroundColor(Color.white.opacity(0.7))
            .frame(width: 44, alignment: .trailing)
    }

    private var durationLabel: some View {
        Text(fmtTime(m.duration))
            .font(.caption.monospacedDigit()).foregroundColor(Color.white.opacity(0.7))
            .frame(width: 44, alignment: .leading)
    }

    @ViewBuilder
    private var bottomBar: some View {
        Group {
            if vsc == .compact {
                HStack(spacing: 4) {
                    speedMenu
                    ccMenu
                    skipButton(false)
                    playButton
                    skipButton(true)
                    timeLabel
                    TimelineBar(m: m)
                    durationLabel
                    volumeButton
                    pipButton
                    moreMenu
                }
            } else {
                VStack(spacing: 2) {
                    HStack(spacing: 10) {
                        timeLabel
                        TimelineBar(m: m)
                        durationLabel
                    }
                    HStack(spacing: 4) {
                        speedMenu
                        ccMenu
                        Spacer(minLength: 4)
                        skipButton(false)
                        playButton
                        skipButton(true)
                        Spacer(minLength: 4)
                        volumeButton
                        pipButton
                        moreMenu
                    }
                }
            }
        }
        .padding(.horizontal, vsc == .compact ? 8 : 14)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(Color(red: 0.07, green: 0.08, blue: 0.11))
    }
}
