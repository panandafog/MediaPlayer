import AuthenticationServices
import Combine
import Foundation
import SonoraKit
import SonoraDemoSupport

enum LibrarySource: String, CaseIterable, Identifiable {
    case apple = "Apple Music"
    case sonora = "Sonora"
    var id: String { rawValue }
    static let preferenceKey = "library.selectedSource"
}

typealias SonoraTrack = SonoraKit.Track

struct SonoraCatalog: Sendable {
    let revision = UUID()
    let tracks: [SonoraTrack]
    let byID: [String: SonoraTrack]
    private let terms: [String]

    nonisolated init(_ tracks: [SonoraTrack]) {
        var unique: [String: SonoraTrack] = [:]
        self.tracks = tracks.filter { track in
            guard unique[track.id] == nil else { return false }
            unique[track.id] = track
            return true
        }
        byID = unique
        terms = self.tracks.map { Self.fold([$0.title, $0.artist, $0.album, $0.folder].joined(separator: " ")) }
    }

    nonisolated private static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    nonisolated func search(_ query: String, limit: Int? = nil) -> [SonoraTrack] {
        let words = Self.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return limit.map { Array(tracks.prefix($0)) } ?? tracks }
        var matches: [SonoraTrack] = []
        for index in tracks.indices {
            if Task.isCancelled { break }
            if words.allSatisfy(terms[index].contains) {
                matches.append(tracks[index])
                if matches.count == limit { break }
            }
        }
        return matches
    }

    @concurrent nonisolated func quickSearch(_ query: String) async -> [SonoraTrack] {
        search(query, limit: 50)
    }
}

/// Each login or demo has its own artwork cache and playback identity.
@MainActor
final class SonoraSession {
    let client: SonoraClient
    let demo: Bool
    private(set) var isActive = true
    private let covers = NSCache<NSString, NSData>()
    private var coverRequests: [String: Task<Data?, Error>] = [:]
    var expired: (() -> Void)?

    init(client: SonoraClient, demo: Bool) {
        self.client = client
        self.demo = demo
        covers.totalCostLimit = 24 * 1024 * 1024
    }

    func invalidate() {
        isActive = false
        expired = nil
        for request in coverRequests.values { request.cancel() }
        coverRequests.removeAll()
        covers.removeAllObjects()
    }

    func cover(_ track: SonoraTrack) async -> Data? {
        guard isActive, !track.cover.isEmpty else { return nil }
        let key = track.cover as NSString
        if let cached = covers.object(forKey: key) { return cached as Data }
        // Visible rows from one album share the same request.
        if let pending = coverRequests[track.cover] {
            let data = try? await pending.value
            return isActive && !Task.isCancelled ? data : nil
        }
        let pending = Task { [client] in try await client.cover(for: track) }
        coverRequests[track.cover] = pending
        defer { coverRequests[track.cover] = nil }
        do {
            guard let data = try await pending.value, isActive else { return nil }
            covers.setObject(data as NSData, forKey: key, cost: data.count)
            return Task.isCancelled ? nil : data
        } catch SonoraError.signInRequired {
            expired?()
        } catch {}
        return nil
    }
}

@MainActor
final class SonoraLibrary: ObservableObject {
    @Published private(set) var session: SonoraSession?
    @Published private(set) var catalog = SonoraCatalog([])
    @Published private(set) var isLoading = false
    @Published var message: String?
    @Published var query = ""
    @Published var revealID: String?
    private let server = SonoraClient()
    private var generation = UUID()
    var onDisconnect: (() -> Void)?

    func restore() async {
        guard !isLoading else { return }
        if session == nil { await connect() }
        else if catalog.tracks.isEmpty { await refresh() }
    }

    func connect(window: ASPresentationAnchor? = nil, demo: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        message = nil
        let request = generation
        defer { if request == generation { isLoading = false } }
        do {
            let client: SonoraClient
            if demo {
                client = try SonoraDemo.makeClient()
            } else {
                client = server
                if try await !server.isSignedIn() {
                    guard let window else { return }
                    try await server.signIn(presenting: window)
                }
            }
            guard request == generation else { return }
            let newSession = SonoraSession(client: client, demo: demo)
            newSession.expired = { [weak self, weak newSession] in
                guard let self, let newSession, session === newSession else { return }
                clear()
                message = "Your Sonora session expired. Sign in again."
            }
            session?.invalidate()
            if session != nil { onDisconnect?() }
            session = newSession
            query = ""
            catalog = SonoraCatalog([])
            try await load(newSession)
        } catch { handle(error, request: request) }
    }

    func refresh() async {
        guard let session, !isLoading else { return }
        let request = generation
        isLoading = true
        message = nil
        defer { if request == generation { isLoading = false } }
        do { try await load(session) } catch { handle(error, request: request) }
    }

    @concurrent private nonisolated static func fetch(_ client: SonoraClient) async throws -> SonoraCatalog {
        SonoraCatalog(try await client.library())
    }

    private func load(_ source: SonoraSession) async throws {
        let latest = try await Self.fetch(source.client)
        guard session === source else { return }
        catalog = latest
    }

    private func handle(_ error: Error, request: UUID) {
        guard request == generation, !(error is CancellationError) else { return }
        if case SonoraError.signInRequired = error { clear() }
        message = Self.describe(error)
    }

    func disconnect() async {
        guard let session else { return }
        clear()
        guard !session.demo else { return }
        isLoading = true
        defer { isLoading = false }
        do { try await server.logout() }
        catch { message = "Could not confirm sign-out with Sonora. Check your connection." }
    }

    private func clear() {
        generation = UUID()
        onDisconnect?()
        session?.invalidate()
        session = nil
        catalog = SonoraCatalog([])
        isLoading = false
        query = ""
        revealID = nil
        message = nil
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case SonoraError.signInRequired: "Sign in to Sonora again."
        case SonoraError.forbidden: "Your Clavis ID does not have permission for this action."
        case SonoraError.conflict: "The Pi queue changed. Check the latest queue and try again."
        case SonoraError.foreignQueue: "Another player owns this queue."
        case SonoraError.offline: "Raspberry Pi is offline."
        case SonoraError.notFound, SonoraError.invalidRange, SonoraError.streamChanged:
            "This track changed. Refresh the Sonora library."
        case SonoraError.rateLimited: "Too many requests. Try again in a moment."
        case SonoraError.keychain: "Sonora could not access Keychain."
        case SonoraError.browserUnavailable: "Could not open the sign-in window."
        case SonoraError.invalidRequest: "This action is unavailable for the current queue."
        default: "Could not complete the Sonora request. Check your connection and try again."
        }
    }
}
