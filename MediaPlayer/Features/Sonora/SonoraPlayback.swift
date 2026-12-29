import AVFoundation
import Combine
import SonoraKit

extension PlaybackQueue where Track == SonoraTrack {
    func destination(delta: Int, automatic: Bool) -> Int? {
        if automatic && mode.repeatMode == .one { return index }
        if entries.indices.contains(index + delta) { return index + delta }
        guard mode.repeatMode == .queue else { return nil }
        return delta > 0 ? 0 : entries.count - 1
    }
}

@MainActor
final class SonoraPlayback {
    private let engine = AVPlayer()
    private var subscriptions = Set<AnyCancellable>()
    private var loading: Task<Void, Never>?
    private var request = UUID()
    private(set) var session: SonoraSession?
    private(set) var queue: PlaybackQueue<SonoraTrack>?
    private(set) var isPlaying = false
    private var finished = false
    let time = PlaybackTimeState()
    var changed: (() -> Void)?
    var report: ((String) -> Void)?
    var active: Bool { session != nil }

    func start(_ next: PlaybackQueue<SonoraTrack>, session: SonoraSession) {
        self.session = session
        queue = next
        prepare()
    }

    func edit(_ edit: (inout PlaybackQueue<SonoraTrack>) -> Void) {
        guard var order = queue else { return }
        edit(&order)
        queue = order
        changed?()
    }

    func select(id: Int) {
        guard let index = queue?.entries.firstIndex(where: { $0.id == id }) else { return }
        queue?.select(index)
        prepare()
    }

    func advance(_ delta: Int, automatic: Bool = false) {
        guard let next = queue?.destination(delta: delta, automatic: automatic) else {
            if automatic { finished = true; pause() }
            else if delta < 0 { seek(to: 0) }
            return
        }
        queue?.select(next)
        prepare()
    }

    func seek(to seconds: Double) {
        guard let track = queue?.current.track else { return }
        let value = PlaybackProgress.normalizedTime(seconds, duration: Double(track.seconds))
        time.update(to: value)
        finished = false
        engine.seek(to: CMTime(seconds: value, preferredTimescale: 600))
    }

    func syncTime() {
        let seconds = engine.currentTime().seconds
        if engine.currentItem != nil, seconds.isFinite, !finished {
            time.update(to: seconds)
        }
        if isPlaying, engine.currentItem?.status == .readyToPlay, engine.timeControlStatus == .paused {
            isPlaying = false
            changed?()
        }
    }

    func pause() {
        isPlaying = false
        engine.pause()
        changed?()
    }

    func toggle() {
        if isPlaying { pause(); return }
        if finished || (engine.currentItem == nil && loading == nil) { prepare(); return }
        isPlaying = true
        if engine.currentItem != nil { playReadyItem() }
        changed?()
    }

    func stop() {
        resetItem()
        queue = nil
        session = nil
        isPlaying = false
        changed?()
    }

    private func resetItem() {
        request = UUID()
        loading?.cancel()
        loading = nil
        subscriptions.removeAll()
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        time.update(to: 0)
        finished = false
    }

    private func prepare() {
        guard let session, let track = queue?.current.track else { return }
        resetItem()
        isPlaying = true
        let token = request
        loading = Task { [weak self] in
            do {
                let item = try await session.client.playerItem(for: track)
                guard let self, request == token, !Task.isCancelled else { return }
                loading = nil
                observe(item, token: token)
                engine.replaceCurrentItem(with: item)
                if time.value > 0 { seek(to: time.value) }
                if isPlaying { playReadyItem() }
            } catch {
                guard let self, self.request == token else { return }
                if case SonoraError.signInRequired = error { session.expired?() }
                else { fail(SonoraLibrary.describe(error)) }
            }
        }
        changed?()
    }

    private func playReadyItem() {
#if os(iOS)
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .default)
            try audio.setActive(true)
        } catch {
            fail("Could not activate audio playback.")
            return
        }
#endif
        engine.play()
    }

    private func fail(_ message: String) {
        resetItem()
        isPlaying = false
        report?(message)
        changed?()
    }

    private func observe(_ item: AVPlayerItem, token: UUID) {
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.request == token else { return }
                    self.advance(1, automatic: true)
                }
            }.store(in: &subscriptions)
        let failed = item.publisher(for: \.status).filter { $0 == .failed }.map { _ in () }
        let stalled = NotificationCenter.default.publisher(
            for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item
        ).map { _ in () }
        failed.merge(with: stalled).prefix(1).sink { [weak self] in
            Task { @MainActor in
                guard let self, self.request == token, let session = self.session else { return }
                let expired = (try? await session.client.isSignedIn()) == false
                guard self.request == token else { return }
                if expired { session.expired?() }
                else { self.fail("The FLAC stream stopped. Check your connection or refresh Sonora.") }
            }
        }.store(in: &subscriptions)
    }
}
