import Foundation
import SonoraKit

/// An isolated fixture. It never uses the network, Keychain or the real Pi.
public enum SonoraDemo {
  public static func makeClient() throws -> SonoraClient {
    let token = UUID().uuidString
    return SonoraClient(
      transport: try Fixture(token: token), store: MemorySession(token), allowsLogin: false)
  }
}

private final class MemorySession: SessionStore, @unchecked Sendable {
  private let lock = NSLock()
  private var value: Session?

  init(_ token: String) { value = Session(token: token, expires: .distantFuture) }

  func read() -> Session? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func save(_ value: Session?) {
    lock.lock()
    defer { lock.unlock() }
    self.value = value
  }
}

private actor Fixture: Transport {
  private let token: String
  private let audio, art: Data
  private var queue = [String]()
  private var position = -1
  private var status = "stop"
  private var elapsed = 0
  private var version = 1
  private var revision: String { "\(version)/\(position)/\(status)" }
  private var receipts = [String: Data]()

  init(token: String) throws {
    self.token = token
    guard let file = Bundle.module.url(forResource: "Tide", withExtension: "flac"),
      let image = Bundle.module.url(forResource: "Tide", withExtension: "png")
    else { throw SonoraError.notFound }
    audio = try Data(contentsOf: file)
    art = try Data(contentsOf: image)
  }

  func send(_ request: URLRequest, limit: Int) async throws -> Reply {
    guard let url = request.url else { throw SonoraError.invalidRequest }
    func reply(_ code: Int, _ data: Data = Data(), _ headers: [String: String] = [:]) -> Reply {
      let http = HTTPURLResponse(
        url: url, statusCode: code, httpVersion: nil, headerFields: headers)!
      return Reply(data: data, http: http)
    }
    guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token else {
      return reply(401)
    }
    switch url.path {
    case "/auth/logout": return reply(204)
    case "/api/v1/library":
      let track: [String: Any] = [
        "id": "tide", "title": "Tide", "artist": "Sonora", "album": "Soundcheck", "number": 1,
        "size": audio.count, "hz": 48000, "bits": 16, "seconds": 18, "cover": "tide",
        "folder": "Soundcheck",
      ]
      return reply(200, try JSONSerialization.data(withJSONObject: [track]))
    case "/api/v1/cover/tide": return reply(200, art, ["Content-Type": "image/png"])
    case "/api/v1/state":
      let current: [String: Any] = [
        "state": status, "revision": revision, "position": position, "elapsed": elapsed,
        "duration": position < 0 ? 0 : 18, "audio": "48000:16:2", "queue": queue, "foreign": false,
        "failed": false,
      ]
      return reply(200, try JSONSerialization.data(withJSONObject: current))
    case "/api/v1/control":
      return reply(try control(request.httpBody))
    case "/api/v1/tracks/tide/stream":
      var headers = [
        "Content-Type": "audio/flac", "ETag": "\"tide\"", "Content-Length": String(audio.count),
        "Accept-Ranges": "bytes",
      ]
      if request.httpMethod == "HEAD" { return reply(200, Data(), headers) }
      guard request.value(forHTTPHeaderField: "If-Range") == headers["ETag"] else {
        return reply(200)
      }
      guard let range = request.value(forHTTPHeaderField: "Range"), range.hasPrefix("bytes=") else {
        return reply(416)
      }
      let parts = range.dropFirst(6).split(separator: "-")
      guard parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]), a >= 0, a <= b,
        b < audio.count
      else { return reply(416) }
      headers["Content-Length"] = String(b - a + 1)
      headers["Content-Range"] = "bytes \(a)-\(b)/\(audio.count)"
      return reply(206, audio.subdata(in: a..<(b + 1)), headers)
    default: return reply(404)
    }
  }

  private struct Command: Decodable {
    let action, revision, request: String
    let tracks: [String]?
    let position, seconds: Int?
  }

  private func control(_ data: Data?) throws -> Int {
    guard let data else { return 400 }
    let command = try JSONDecoder().decode(Command.self, from: data)
    if let previous = receipts[command.request] { return previous == data ? 200 : 409 }
    guard command.revision == revision else { return 409 }
    let tracks = command.tracks ?? []
    guard tracks.allSatisfy({ $0 == "tide" }) else { return 404 }
    let index = command.position ?? -1
    switch command.action {
    case "play":
      guard tracks.indices.contains(index) else { return 400 }
      queue = tracks
      position = index
      status = "play"
      elapsed = 0
    case "add": queue += tracks
    case "pause": status = "pause"
    case "resume": status = "play"
    case "stop":
      status = "stop"
      elapsed = 0
    case "seek": elapsed = command.seconds ?? 0
    case "jump":
      guard queue.indices.contains(index) else { return 400 }
      position = index
      status = "play"
      elapsed = 0
    case "next", "previous":
      guard !queue.isEmpty else { return 400 }
      position = max(0, min(queue.count - 1, position + (command.action == "next" ? 1 : -1)))
      elapsed = 0
      status = "play"
    case "remove":
      guard queue.indices.contains(index) else { return 400 }
      queue.remove(at: index)
      if index < position || position >= queue.count { position -= 1 }
      if queue.isEmpty {
        status = "stop"
        elapsed = 0
      }
    case "playNext":
      guard queue.indices.contains(index), queue.indices.contains(position), position != index
      else { return 400 }
      let id = queue.remove(at: index)
      if index < position { position -= 1 }
      queue.insert(id, at: position + 1)
    default: return 400
    }
    version += 1
    receipts[command.request] = data
    return 200
  }
}
