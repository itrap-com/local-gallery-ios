import AVFoundation
import Combine
import GalleryCore
import Photos
import SwiftUI
import UIKit

/// What a slideshow plays, and the item it starts on.
struct SlideshowStart: Identifiable {
    let id = UUID()
    let assets: PHFetchResult<PHAsset>
    let index: Int
}

/// Plays photos and videos full screen, one after another. Photos stay for the chosen time, videos
/// play to their end. A tap pauses or goes on and shows the controls, which leave by themselves
/// while it plays.
struct SlideshowScreen: View {
    let assets: PHFetchResult<PHAsset>
    @Environment(PhotoLibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @State private var order: SlideshowOrder
    /// Goes up with every slide, so the same item can come again as a new slide.
    @State private var turn = 0
    @State private var isPlaying = true
    /// The last slide's time was up. Play starts over.
    @State private var hasEnded = false
    @State private var showsControls = true
    @State private var loops = true

    init(start: SlideshowStart) {
        assets = start.assets
        _order = State(initialValue: SlideshowOrder(count: start.assets.count, start: start.index))
    }

    /// Anything that changes here gives the controls their full time on screen again.
    private struct ControlsTimer: Equatable {
        let isRunning: Bool
        let turn: Int
        let seconds: Int
        let isShuffled: Bool
        let loops: Bool
    }

    var body: some View {
        ZStack {
            ZStack {
                Color.black
                if order.current < assets.count {
                    let turn = turn
                    Slide(
                        asset: assets.object(at: order.current),
                        imageManager: library.imageManager,
                        seconds: seconds,
                        isPlaying: isPlaying,
                        onEnd: {
                            // The slide that is fading out may still report its end.
                            if turn == self.turn {
                                advance()
                            }
                        }
                    )
                    .id(turn)
                    .transition(.opacity)
                }
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(perform: togglePlaying)
            controls
                .opacity(areControlsVisible ? 1 : 0)
                .allowsHitTesting(areControlsVisible)
                .animation(.easeOut(duration: 0.2), value: areControlsVisible)
        }
        .statusBarHidden(!areControlsVisible)
        .persistentSystemOverlays(areControlsVisible ? .automatic : .hidden)
        .preferredColorScheme(.dark)
        .task(id: ControlsTimer(
            isRunning: isPlaying && showsControls, turn: turn, seconds: seconds, isShuffled: order.isShuffled, loops: loops
        )) {
            guard isPlaying, showsControls else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled {
                showsControls = false
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                isPlaying = false
                showsControls = true
            }
        }
        // The screen stays on only while slides move by themselves.
        .onChange(of: isPlaying, initial: true) { _, isPlaying in
            UIApplication.shared.isIdleTimerDisabled = isPlaying
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var areControlsVisible: Bool { showsControls || !isPlaying || isVoiceOverOn }

    private var seconds: Int { library.settings.value.slideshowSeconds }

    private var controls: some View {
        VStack {
            HStack(spacing: 12) {
                ChromeButton(symbol: "xmark", label: "Close") { dismiss() }
                Spacer()
                Button(action: changeSeconds) {
                    Label("\(seconds) s", systemImage: "timer")
                        .font(.body.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .accessibilityLabel("Time per photo")
                .accessibilityValue("\(seconds) seconds")
                ChromeToggle(symbol: "shuffle", label: "Shuffle", isOn: order.isShuffled) {
                    order.setShuffled(!order.isShuffled)
                }
                ChromeToggle(symbol: "repeat", label: "Loop", isOn: loops) { loops.toggle() }
            }
            Spacer()
            HStack(spacing: 32) {
                ChromeButton(symbol: "backward.fill", label: "Previous") {
                    show { $0.goBack(loops: loops) }
                }
                ChromeButton(
                    symbol: isPlaying ? "pause.fill" : "play.fill",
                    label: isPlaying ? "Pause" : "Play",
                    action: togglePlaying
                )
                ChromeButton(symbol: "forward.fill", label: "Next", action: advance)
            }
        }
        // Larger text would push the controls off the screen.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// Goes to the next choice, and from the longest back to the shortest.
    private func changeSeconds() {
        let choices = GallerySettings.slideshowChoices
        let next = choices.first { $0 > seconds } ?? choices[0]
        library.settings.update { $0.slideshowSeconds = next }
    }

    private func togglePlaying() {
        if hasEnded {
            show { _ = $0.advance(loops: true) }
        }
        isPlaying.toggle()
        showsControls = true
    }

    private func advance() {
        var next = order
        if next.advance(loops: loops) {
            show { $0 = next }
        } else {
            hasEnded = true
            isPlaying = false
        }
    }

    private func show(_ change: (inout SlideshowOrder) -> Void) {
        hasEnded = false
        withAnimation(.easeInOut(duration: 0.6)) {
            change(&order)
            turn += 1
        }
    }
}

/// A round control that is filled in while it is on.
private struct ChromeToggle: View {
    let symbol: String
    let label: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChromeIcon(symbol: symbol, isOn: isOn)
        }
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: symbol) }
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// One item on screen. It says when its time is up.
private struct Slide: View {
    let asset: PHAsset
    let imageManager: PHCachingImageManager
    let seconds: Int
    let isPlaying: Bool
    let onEnd: () -> Void

    @State private var image: UIImage?
    @State private var player: AVPlayer?
    /// A picture is up, or there is nothing to show, so the time starts. A video that plays has its
    /// own end.
    @State private var isCounting = false
    @State private var requests: [PHImageRequestID] = []

    private struct Countdown: Equatable {
        let isRunning: Bool
        let seconds: Int
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            }
            if let player {
                PlayerSurface(player: player)
            }
            if isCounting, image == nil {
                UnavailableMediaNotice(
                    symbol: "exclamationmark.triangle",
                    text: "This item can't be shown. It may be only in iCloud, and Gallery doesn't download it."
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(asset.mediaType == .video ? "Video" : "Photo")
        .accessibilityAddTraits(.isImage)
        .onAppear(perform: load)
        .onDisappear(perform: release)
        .onChange(of: isPlaying) { _, isPlaying in
            if isPlaying {
                player?.play()
            } else {
                player?.pause()
            }
        }
        // iOS may announce the end from a background thread.
        .onReceive(
            NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
                .receive(on: DispatchQueue.main)
        ) { note in
            if let item = player?.currentItem, note.object as? AVPlayerItem === item {
                onEnd()
            }
        }
        .task(id: player.map(ObjectIdentifier.init)) { await startPlayer() }
        .task(id: Countdown(isRunning: isPlaying && isCounting, seconds: seconds)) {
            guard isPlaying, isCounting else { return }
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled {
                onEnd()
            }
        }
    }

    private func load() {
        guard requests.isEmpty else { return }
        let isVideo = asset.mediaType == .video
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        requests.append(imageManager.requestImage(
            for: asset,
            targetSize: PhotoPage.screenPixels,
            contentMode: .aspectFit,
            options: options
        ) { result, _ in
            if let result {
                image = result
            }
            if !isVideo {
                isCounting = true
            }
        })
        guard isVideo else { return }
        let videoOptions = PHVideoRequestOptions()
        videoOptions.deliveryMode = .automatic
        videoOptions.isNetworkAccessAllowed = false
        // The result arrives on a queue of its own. A slide that was released meanwhile has no
        // requests left and ignores it.
        requests.append(imageManager.requestPlayerItem(forVideo: asset, options: videoOptions) { item, _ in
            Task { @MainActor in
                guard !requests.isEmpty else { return }
                guard let item else {
                    isCounting = true
                    return
                }
                VideoPage.preparePlaybackAudio()
                player = AVPlayer(playerItem: item)
            }
        })
    }

    private func release() {
        requests.forEach(imageManager.cancelImageRequest)
        requests = []
        player?.pause()
        player = nil
    }

    /// Plays a video that just arrived, unless the slideshow was paused meanwhile. One that turns
    /// out to be unplayable counts down like a photo, so the slideshow never gets stuck.
    private func startPlayer() async {
        guard let player, let item = player.currentItem else { return }
        if isPlaying {
            player.play()
        }
        for await status in item.publisher(for: \.status).values where status == .failed {
            self.player = nil
            isCounting = true
        }
    }
}

/// A video without any controls.
private struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    final class Surface: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.playerLayer?.videoGravity = .resizeAspect
        surface.playerLayer?.player = player
        return surface
    }

    func updateUIView(_ surface: Surface, context: Context) {
        if surface.playerLayer?.player !== player {
            surface.playerLayer?.player = player
        }
    }
}
