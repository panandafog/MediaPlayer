//
//  MusicPlayerViewModel.swift
//  MediaPlayer
//
//

import Combine
import Foundation
import MusicKit
import OSLog
import SonoraKit

private enum PlaybackPolicy {
    static let progressUpdateInterval: TimeInterval = 0.5
    static let stateRefreshDelays: [UInt64] = [
        0,
        100_000_000,
        300_000_000,
        750_000_000
    ]
    static let recoverableErrorCodes: Set<Int> = [2, 6, 9]
    static let meaningfulProgressChange: TimeInterval = 2
    static let playbackVerificationAttemptCount = 5
    static let playbackVerificationDelay: UInt64 = 150_000_000
    static let newTrackProgressTolerance: TimeInterval = 1.5
    static let newTrackProgressGuardInterval: TimeInterval = 5
    static let seekProgressTolerance: TimeInterval = 1.5
    static let seekProgressGuardInterval: TimeInterval = 3
}

private struct PlaybackTimeTransition {
    let songID: MusicItemID
    let startedAt: Date
}

struct PlaybackSeekTransition {
    let targetTime: TimeInterval
    let startedAt: Date

    func shouldUseNativeTime(
        _ nativeTime: TimeInterval,
        at date: Date,
        isPlaying: Bool
    ) -> Bool {
        let elapsed = max(date.timeIntervalSince(startedAt), 0)
        guard elapsed < PlaybackPolicy.seekProgressGuardInterval else {
            return true
        }

        let latestExpectedTime = targetTime + (isPlaying ? elapsed : 0)
        return nativeTime.isFinite
            && nativeTime >= targetTime - PlaybackPolicy.seekProgressTolerance
            && nativeTime <= latestExpectedTime + PlaybackPolicy.seekProgressTolerance
    }

    func isExpired(at date: Date) -> Bool {
        date.timeIntervalSince(startedAt) >= PlaybackPolicy.seekProgressGuardInterval
    }
}

@MainActor
final class MusicPlayerViewModel: ObservableObject {
    @Published var librarySource = LibrarySource(rawValue: UserDefaults.standard.string(
        forKey: LibrarySource.preferenceKey
    ) ?? "") ?? .apple {
        didSet { UserDefaults.standard.set(librarySource.rawValue, forKey: LibrarySource.preferenceKey) }
    }
    let sonora = SonoraLibrary()
    private let stream = SonoraPlayback()
    @Published private var appleSong: Song?
    var currentSong: Song? { stream.active ? nil : appleSong }
    var currentTrack: PlayerTrack? {
        if let source = stream.session, let track = stream.queue?.current.track {
            return .sonora(track, source)
        }
        return appleSong.map(PlayerTrack.apple)
    }
    @Published private(set) var playbackStatus: MusicPlayer.PlaybackStatus = .stopped
    @Published private(set) var errorMessage: String?
    @Published private var queue: PlaybackQueue<Song>?
    var playbackMode: PlaybackMode { stream.queue?.mode ?? queue?.mode ?? PlaybackMode() }

    let sleepTimer = PlaybackSleepTimer()
    private let appleTime = PlaybackTimeState()
    var playbackTime: PlaybackTimeState { stream.active ? stream.time : appleTime }
    let currentSongState = CurrentSongState()

    private let player = ApplicationMusicPlayer.shared
    private let restorationStore: PlaybackRestorationStore
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PlayerApp",
        category: "MusicPlayer"
    )
    private var stateCancellable: AnyCancellable?
    private var queueCancellable: AnyCancellable?
    private var playbackTimeCancellable: AnyCancellable?
    private var playerStateRefreshTask: Task<Void, Never>?
    private var playbackRequestID = UUID()
    private var nativeIndices: [Int] = []
    private var nativeOccurrenceIDs: [Int] = []
    private var queueNeedsSaving = false
    private var recordedCurrentTrack = false
    private var didAttemptPlaybackRestoration = false
    private var isRestoringPlayback = false
    private var isReplacingPlaybackQueue = false
    private var lastPersistedIndex: Int?
    private var lastPersistedPlaybackTime: TimeInterval?
    private var playbackTimeTransition: PlaybackTimeTransition?
    private var playbackSeekTransition: PlaybackSeekTransition?

    init(restorationStore: PlaybackRestorationStore? = nil) {
        self.restorationStore = restorationStore ?? PlaybackRestorationStore()
        stream.changed = { [weak self] in self?.objectWillChange.send() }
        stream.report = { [weak self] in self?.errorMessage = $0 }
        sonora.onDisconnect = { [weak self] in self?.stopStream() }
        subscribeToPlayerState()
        subscribeToQueue()
        subscribeToPlaybackTime()
        syncPlayerState()
    }

    var isPlaying: Bool {
        stream.active ? stream.isPlaying : playbackStatus == .playing
    }

    struct UpcomingTrack: Identifiable {
        let id: Int
        let track: PlayerTrack
    }

    var hasUpcoming: Bool { !(stream.queue?.upcoming.isEmpty ?? queue?.upcoming.isEmpty ?? true) }

    var upcoming: AnyRandomAccessCollection<UpcomingTrack> {
        if let source = stream.session, let entries = stream.queue?.upcoming {
            return AnyRandomAccessCollection(entries.lazy.map {
                UpcomingTrack(id: $0.id, track: .sonora($0.track, source))
            })
        }
        let entries = queue?.upcoming ?? []
        return AnyRandomAccessCollection(entries.lazy.map { UpcomingTrack(id: $0.id, track: .apple($0.track)) })
    }

    func playSonora(_ tracks: [SonoraTrack], at index: Int, session: SonoraSession) {
        guard session === sonora.session,
              let order = PlaybackQueue(tracks, startingAt: index, mode: stream.queue?.mode ?? PlaybackMode())
        else { return }
        if !stream.active { savePlaybackPosition() }
        _ = beginPlaybackRequest()
        if appleSong != nil || player.state.playbackStatus == .playing { player.pause() }
        currentSongState.update(to: nil, source: nil)
        stream.start(order, session: session)
    }

    func enqueueSonora(_ tracks: [SonoraTrack], at placement: QueuePlacement, session: SonoraSession) {
        guard session === sonora.session else { return }
        guard stream.active else {
            if appleSong == nil { playSonora(tracks, at: 0, session: session) }
            else { errorMessage = "Start a Sonora track before adding songs to its queue." }
            return
        }
        stream.edit { $0.enqueue(tracks, at: placement) }
    }

    private func stopStream() {
        guard stream.active else { return }
        stream.stop()
        currentSongState.update(to: appleSong?.id, source: queue?.current.source)
        syncPlayerState()
    }

    func play(at index: Int, in songs: [Song], playlistID: String? = nil) async {
        guard songs.indices.contains(index) else { return }
        stopStream()
        guard let order = PlaybackQueue(songs, startingAt: index, mode: playbackMode, playlistID: playlistID) else { return }
        await playPreparedQueue(order)
    }

    func playFromCurrentQueue(id: Int) async {
        if stream.active { stream.select(id: id); return }
        guard var order = queue, let index = order.entries.firstIndex(where: { $0.id == id }) else { return }
        order.select(index)
        await playPreparedQueue(order)
    }

    func enqueue(_ songs: [Song], at placement: QueuePlacement, playlistID: String? = nil) async {
        guard !songs.isEmpty else { return }
        guard !stream.active else {
            errorMessage = "Start an Apple Music track before adding songs to its queue."
            return
        }
        if queue == nil {
            await play(at: 0, in: songs, playlistID: playlistID)
        } else {
            editQueue { $0.enqueue(songs, at: placement, playlistID: playlistID) }
        }
    }

    func enqueue(_ playlist: Playlist, at placement: QueuePlacement) async {
        do {
            let songs = try await MusicKitLibraryService().fetchSongs(in: playlist)
            guard !songs.isEmpty else {
                errorMessage = "This playlist has no songs."
                return
            }
            await enqueue(songs, at: placement, playlistID: playlist.id.rawValue)
        } catch {
            report("Could not load this playlist.", error: error)
        }
    }

    func removeUpcoming(ids: Set<Int>) {
        if stream.active { stream.edit { $0.remove(ids: ids) }; return }
        editQueue { $0.remove(ids: ids) }
    }

    func moveUpcoming(from offsets: IndexSet, to destination: Int, firstID: Int?) {
        if stream.active {
            stream.edit { $0.move(from: offsets, to: destination, expectedFirstID: firstID) }
            return
        }
        editQueue { $0.move(from: offsets, to: destination, expectedFirstID: firstID) }
    }

    private func editQueue(_ edit: (inout PlaybackQueue<Song>) -> Void) {
        syncQueueState()
        guard var order = queue else { return }
        edit(&order)
        queue = order
        queueNeedsSaving = true
        if !nativeIndices.isEmpty { updateNativeWindow() }
        persistPlaybackSnapshot(force: true)
    }

    func setSleepTimer(minutes: Int) {
        sleepTimer.schedule(seconds: Double(minutes) * 60) { [weak self] in
            guard let self else { return }
            if stream.active { stream.pause(); return }
            // Expiry must never start playback if the user already paused.
            player.pause()
            syncPlaybackState()
            savePlaybackPosition()
        }
    }

    func togglePlayback() async {
        if stream.active { stream.toggle(); return }
        guard !isReplacingPlaybackQueue else { return }
        if isPlaying {
            _ = beginPlaybackRequest()
            player.pause()
            syncPlaybackState()
            savePlaybackPosition()
            return
        }

        guard currentSong != nil else {
            return
        }

        let requestID = beginPlaybackRequest()

        do {
            try await player.play()
            guard isCurrentPlaybackRequest(requestID) else { return }
            syncPlaybackState()
        } catch {
            guard isCurrentPlaybackRequest(requestID) else {
                return
            }

            guard let queue else {
                report("Could not resume playback.", error: error)
                return
            }

            await recoverPlayback(
                queue,
                requestID: requestID,
                originalError: error,
                playbackTime: playbackTime.value
            )
        }
    }

    func skipToNextSong() async {
        if stream.active { stream.advance(1); return }
        do {
            try await player.skipToNextEntry()
            schedulePlayerStateRefresh()
        } catch {
            report("Could not skip to the next track.", error: error)
        }
    }

    func skipToPreviousSong() async {
        if stream.active { stream.advance(-1); return }
        do {
            try await player.skipToPreviousEntry()
            schedulePlayerStateRefresh()
        } catch {
            report("Could not skip to the previous track.", error: error)
        }
    }

    func setPlaybackMode(_ mode: PlaybackMode) {
        if stream.active { stream.edit { $0.setMode(mode) }; return }
        guard mode != playbackMode else { return }
        editQueue { $0.setMode(mode) }
    }

    func seek(to time: TimeInterval) {
        if stream.active { stream.seek(to: time); return }
        let normalizedTime = PlaybackProgress.normalizedTime(
            time,
            duration: currentSong?.duration
        )
        playbackTimeTransition = nil
        playbackSeekTransition = PlaybackSeekTransition(
            targetTime: normalizedTime,
            startedAt: Date()
        )
        player.playbackTime = normalizedTime
        playbackTime.update(to: normalizedTime)
        persistPlaybackSnapshot(force: true)
    }

    func refreshPlaybackState() {
        subscribeToQueue()
        schedulePlayerStateRefresh()
    }

    func refreshMetadata(from librarySongs: [Song]) {
        guard queue != nil, !librarySongs.isEmpty else { return }
        let songsByID = Dictionary(librarySongs.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })

        if let appleSong, let updatedSong = songsByID[appleSong.id] {
            self.appleSong = updatedSong
        }
        queue?.updateTracks { songsByID[$0.id] ?? $0 }
    }

    func savePlaybackPosition() {
        syncPlayerState()
        persistPlaybackSnapshot(force: true)
    }

    func restorePlaybackIfNeeded(
        from librarySongs: [Song],
        startsPlaying: Bool
    ) async {
        syncPlayerState()

        guard librarySource == .apple, !stream.active, !didAttemptPlaybackRestoration,
              currentSong == nil,
              !librarySongs.isEmpty,
              let snapshot = restorationStore.load() else {
            return
        }

        didAttemptPlaybackRestoration = true

        let songsByID = librarySongs.reduce(into: [MusicItemID: Song]()) { songsByID, song in
            songsByID[song.id] = song
        }
        guard let restored = snapshot.restore(lookup: { songsByID[$0] }) else { return }
        let time = restored.current.id == snapshot.currentIndex ? snapshot.playbackTime : 0
        let restorationRequestID = playbackRequestID
        isRestoringPlayback = true
        setPlaybackQueue(restored)
        updateNativeWindow(replacing: true)
        playbackTime.update(to: time)

        do {
            try await player.prepareToPlay()
        } catch {
            logger.warning(
                "Could not prepare restored playback. \(error.localizedDescription, privacy: .public)"
            )
        }

        guard !Task.isCancelled,
              isCurrentPlaybackRequest(restorationRequestID),
              queue?.current.id == restored.current.id else {
            isRestoringPlayback = false
            persistPlaybackSnapshot(force: true)
            return
        }

        if !startsPlaying {
            player.pause()
        }
        isRestoringPlayback = false
        seek(to: time)

        if startsPlaying {
            await togglePlayback()
        } else {
            updatePlaybackStatus(player.state.playbackStatus)
        }
    }

    func clearError() {
        errorMessage = nil
    }

    private func subscribeToPlayerState() {
        stateCancellable = player.state.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.schedulePlayerStateRefresh()
            }
    }

    private func subscribeToQueue() {
        queueCancellable = player.queue.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.syncQueueStateAfterPublishedChange()
            }
    }

    private func subscribeToPlaybackTime() {
        playbackTimeCancellable = Timer.publish(
            every: PlaybackPolicy.progressUpdateInterval,
            on: .main,
            in: .common
        )
            .autoconnect()
            .sink { [weak self] _ in
                self?.syncPlayerState()
            }
    }

    private func syncQueueStateAfterPublishedChange() {
        schedulePlayerStateRefresh()
    }

    private func schedulePlayerStateRefresh() {
        playerStateRefreshTask?.cancel()
        playerStateRefreshTask = Task { @MainActor [weak self] in
            for delay in PlaybackPolicy.stateRefreshDelays {
                if delay > 0 {
                    do {
                        try await Task.sleep(nanoseconds: delay)
                    } catch {
                        return
                    }
                }

                guard let self else {
                    return
                }

                syncPlayerState()
            }
        }
    }

    private func syncPlayerState() {
        if stream.active {
            if player.state.playbackStatus == .playing { player.pause() }
            stream.syncTime()
            return
        }
        syncQueueState()
        syncPlaybackState()
    }

    private func syncPlaybackState() {
        updatePlaybackStatus(player.state.playbackStatus)
        if isPlaying, !isReplacingPlaybackQueue, !isRestoringPlayback, !recordedCurrentTrack,
           let currentSong, player.queue.currentEntry != nil {
            recordedCurrentTrack = true
            NotificationCenter.default.post(name: .trackfoldPlaybackStarted, object: currentSong.id.rawValue)
        }
        syncPlaybackTime()
    }

    private func syncQueueState() {
        guard !isReplacingPlaybackQueue else {
            return
        }

        syncCurrentSongFromPlayerQueue()
    }

    private func syncCurrentSongFromPlayerQueue() {
        guard let entry = player.queue.currentEntry else { return }
        let entries = player.queue.entries
        guard entries.count == nativeIndices.count,
              let position = entries.firstIndex(where: { $0.id == entry.id }),
              let queue, queue.index != nativeIndices[position] else { return }

        let index = nativeIndices[position]
        self.queue?.select(index)
        updateCurrentSong(queue.entries[index].track)
        if PlaybackQueueWindow.needsRefill(
            nativeIndices, current: index, count: queue.entries.count,
            repeating: queue.mode.repeatMode == .queue
        ) {
            updateNativeWindow()
        }
        persistPlaybackSnapshot(force: true)
    }

    private func syncPlaybackTime() {
        guard !isRestoringPlayback, !isReplacingPlaybackQueue else {
            return
        }

        let nativeTime = player.playbackTime
        if let seekTransition = playbackSeekTransition {
            let now = Date()
            guard seekTransition.shouldUseNativeTime(
                nativeTime,
                at: now,
                isPlaying: isPlaying
            ) else {
                // MusicKit can briefly publish an old or intermediate position
                // after a seek. Keep the slider at the position the user chose.
                return
            }

            if seekTransition.isExpired(at: now) {
                playbackSeekTransition = nil
            }
        }

        if let transition = playbackTimeTransition,
           transition.songID == currentSong?.id {
            let elapsed = max(Date().timeIntervalSince(transition.startedAt), 0)
            // The queue can identify the new song before MusicKit stops reporting
            // the previous song's position. Keep the new slider at zero meanwhile.
            guard nativeTime.isFinite,
                  nativeTime >= 0,
                  nativeTime <= elapsed + PlaybackPolicy.newTrackProgressTolerance else {
                return
            }

            if elapsed >= PlaybackPolicy.newTrackProgressGuardInterval {
                playbackTimeTransition = nil
            }
        }

        let normalizedTime = PlaybackProgress.normalizedTime(
            nativeTime,
            duration: currentSong?.duration
        )
        playbackTime.update(to: normalizedTime)
        persistPlaybackSnapshot()
    }

    private func updatePlaybackStatus(_ playbackStatus: MusicPlayer.PlaybackStatus) {
        guard self.playbackStatus != playbackStatus else {
            return
        }

        self.playbackStatus = playbackStatus
    }

    private func updateCurrentSong(_ song: Song) {
        recordedCurrentTrack = false
        beginNewTrack(at: song)
        appleSong = song
        currentSongState.update(to: song.id, source: queue?.current.source)
    }

    private func beginNewTrack(at song: Song) {
        playbackSeekTransition = nil
        playbackTimeTransition = PlaybackTimeTransition(
            songID: song.id,
            startedAt: Date()
        )
        playbackTime.update(to: 0)
    }

    private func setPlaybackQueue(_ order: PlaybackQueue<Song>) {
        queue = order
        queueNeedsSaving = true
        nativeIndices = []
        nativeOccurrenceIDs = []
        updateCurrentSong(order.current.track)
        persistPlaybackSnapshot(force: true)
    }

    private func updateNativeWindow(replacing: Bool = false) {
        guard let queue else { return }
        let indices = PlaybackQueueWindow.indices(
            count: queue.entries.count, current: queue.index,
            repeating: queue.mode.repeatMode == .queue
        )
        let ids = indices.map { queue.entries[$0].id }
        nativeIndices = indices
        defer { applyNativePlaybackMode() }
        guard replacing || ids != nativeOccurrenceIDs else { return }

        // Retaining the native current entry keeps audio and playback time intact
        // while changing the tracks around it, including identical songs.
        let oldEntries = player.queue.entries
        let reusable = !replacing && oldEntries.count == nativeOccurrenceIDs.count
            ? Dictionary(uniqueKeysWithValues: zip(nativeOccurrenceIDs, oldEntries)) : [:]
        let entries = indices.map { index in
            let item = queue.entries[index]
            return reusable[item.id] ?? MusicPlayer.Queue.Entry(item.track)
        }
        nativeOccurrenceIDs = ids
        if replacing {
            guard let start = indices.firstIndex(of: queue.index) else { return }
            player.queue = ApplicationMusicPlayer.Queue(entries, startingAt: entries[start])
            subscribeToQueue()
        } else {
            var updated = oldEntries
            updated.replaceSubrange(updated.indices, with: entries)
            player.queue.entries = updated
        }
    }

    private func beginPlaybackRequest() -> UUID {
        isRestoringPlayback = false
        isReplacingPlaybackQueue = false
        let requestID = UUID()
        playbackRequestID = requestID
        errorMessage = nil
        return requestID
    }

    private func isCurrentPlaybackRequest(_ requestID: UUID) -> Bool {
        playbackRequestID == requestID
    }

    private func startPlayback(
        _ order: PlaybackQueue<Song>,
        requestID: UUID,
        playbackTime: TimeInterval? = nil
    ) async throws {
        isReplacingPlaybackQueue = true
        defer {
            if isCurrentPlaybackRequest(requestID) {
                isReplacingPlaybackQueue = false
            }
        }

        player.stop()
        // Publish immediately so edits made while MusicKit stops the old
        // session apply to the new queue and survive the asynchronous start.
        setPlaybackQueue(order)
        try await Task.sleep(nanoseconds: 100_000_000)

        try ensureCurrentPlaybackRequest(requestID)
        updateNativeWindow(replacing: true)
        await Task.yield()

        try ensureCurrentPlaybackRequest(requestID)
        if let playbackTime {
            playbackTimeTransition = nil
            playbackSeekTransition = nil
            player.playbackTime = playbackTime
            self.playbackTime.update(to: playbackTime)
        }
        applyNativePlaybackMode()
        try await player.play()
        try ensureCurrentPlaybackRequest(requestID)
        applyNativePlaybackMode()
    }

    private func recoverPlayback(
        _ order: PlaybackQueue<Song>,
        requestID: UUID,
        originalError: Error,
        playbackTime: TimeInterval? = nil
    ) async {
        guard isRecoverablePlaybackError(originalError) else {
            await reportPlaybackErrorUnlessPlaying(
                originalError,
                expectedSong: order.current.track,
                requestID: requestID
            )
            return
        }

        logger.warning(
            "Playback start failed; reconnecting the application player. \(originalError.localizedDescription, privacy: .public)"
        )

        syncPlaybackState()

        do {
            try await startPlayback(
                order,
                requestID: requestID,
                playbackTime: playbackTime
            )
            schedulePlayerStateRefresh()
        } catch {
            guard isCurrentPlaybackRequest(requestID) else {
                return
            }

            await reportPlaybackErrorUnlessPlaying(
                error,
                expectedSong: order.current.track,
                requestID: requestID
            )
        }
    }

    private func ensureCurrentPlaybackRequest(_ requestID: UUID) throws {
        guard isCurrentPlaybackRequest(requestID) else {
            throw CancellationError()
        }
    }

    private func isRecoverablePlaybackError(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == "MPMusicPlayerControllerErrorDomain"
            && PlaybackPolicy.recoverableErrorCodes.contains(error.code)
    }

    private func applyNativePlaybackMode() {
        player.state.shuffleMode = .off
        // Larger queues wrap within the sliding window, not at its boundaries.
        if playbackMode.repeatMode == .queue && nativeIndices.count < (queue?.entries.count ?? 0) {
            player.state.repeatMode = MusicPlayer.RepeatMode.none
        } else {
            player.state.repeatMode = playbackMode.nativeRepeatMode
        }
    }

    private func playPreparedQueue(_ order: PlaybackQueue<Song>) async {
        let requestID = beginPlaybackRequest()

        do {
            try await startPlayback(
                order,
                requestID: requestID
            )
            schedulePlayerStateRefresh()
        } catch {
            guard isCurrentPlaybackRequest(requestID) else {
                return
            }

            await recoverPlayback(
                queue ?? order,
                requestID: requestID,
                originalError: error
            )
        }
    }

    private func persistPlaybackSnapshot(force: Bool = false) {
        guard !stream.active, !isRestoringPlayback else {
            return
        }

        guard let queue else { return }
        let time = PlaybackProgress.normalizedTime(playbackTime.value, duration: currentSong?.duration)
        guard force || lastPersistedIndex != queue.index ||
                abs((lastPersistedPlaybackTime ?? 0) - time) >= PlaybackPolicy.meaningfulProgressChange
        else { return }

        if queueNeedsSaving {
            do {
                try restorationStore.save(PlaybackRestorationSnapshot(
                    queueSongIDs: queue.entries.map { $0.track.id },
                    currentIndex: queue.index,
                    playbackTime: time,
                    mode: queue.mode,
                    originalIndices: queue.originalIndices,
                    sources: queue.entries.enumerated().reduce(into: [:]) { sources, pair in
                        if let source = pair.element.source { sources[pair.offset] = source }
                    }
                ))
                queueNeedsSaving = false
            } catch {
                logger.error("Could not save playback queue. \(error.localizedDescription, privacy: .public)")
            }
        } else {
            restorationStore.savePosition(index: queue.index, time: time)
        }
        lastPersistedIndex = queue.index
        lastPersistedPlaybackTime = time
    }

    private func reportPlaybackErrorUnlessPlaying(
        _ error: Error,
        expectedSong: Song,
        requestID: UUID
    ) async {
        // MusicKit on macOS can report a queue interruption after playback has
        // already started. Only surface the error if the requested song did not win.
        for attempt in 0..<PlaybackPolicy.playbackVerificationAttemptCount {
            guard isCurrentPlaybackRequest(requestID) else {
                return
            }

            syncPlayerState()

            if playbackStatus == .playing,
               case let .song(song) = player.queue.currentEntry?.item,
               song.id == expectedSong.id {
                return
            }

            if attempt < PlaybackPolicy.playbackVerificationAttemptCount - 1 {
                try? await Task.sleep(
                    nanoseconds: PlaybackPolicy.playbackVerificationDelay
                )
            }
        }

        report("Could not start playback.", error: error)
    }

    private func report(_ message: String, error: Error) {
        logger.error("\(message, privacy: .public) \(error.localizedDescription, privacy: .public)")
        errorMessage = message
    }
}
