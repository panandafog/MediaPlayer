import Foundation

public struct Track: Decodable, Identifiable, Hashable, Sendable {
  public let id: String
  public let size: Int64
  public let artist, album, title: String
  public let number, hz, bits, seconds: Int
  public let cover, folder: String
}

public struct PlayerState: Decodable, Sendable {
  public enum Status: String, Decodable, Sendable { case play, pause, stop, offline }
  public let state: Status
  public let revision: String
  public let position: Int
  public let elapsed, duration: Double
  public let audio: String
  public let queue: [String]
  public let foreign, failed: Bool
}

public enum PiCommand: Sendable {
  case play(tracks: [String], startAt: Int = 0, replaceForeign: Bool = false)
  case add(tracks: [String])
  case jump(position: Int)
  case remove(position: Int)
  case playNext(position: Int)
  case pause, resume, stop, next, previous
  case seek(seconds: Int)
}

public struct StreamInfo: Sendable, Equatable {
  public let id: String
  public let size: Int64
  public let etag: String
  let sessionID: UUID
}

public enum SonoraError: Error, Equatable, Sendable {
  case signInRequired, invalidCallback, authenticationInProgress, browserUnavailable
  case invalidRequest, forbidden, notFound, invalidResponse, streamChanged, invalidRange
  case offline, foreignQueue, conflict
  case rateLimited(retryAfter: Int?)
  case serviceUnavailable
  case keychain(Int32)
  case server(Int)
}

package struct Session: Codable, Sendable {
  let id: UUID
  package let token: String
  package let expires: Date

  package init(token: String, expires: Date) {
    self.id = UUID()
    self.token = token
    self.expires = expires
  }
}

package protocol SessionStore: Sendable {
  func read() throws -> Session?

  func save(_ value: Session?) throws
}

package struct Reply: Sendable {
  package let data: Data
  package let http: HTTPURLResponse

  package init(data: Data, http: HTTPURLResponse) {
    self.data = data
    self.http = http
  }
}

package protocol Transport: Sendable {
  func send(_ request: URLRequest, limit: Int) async throws -> Reply
}
