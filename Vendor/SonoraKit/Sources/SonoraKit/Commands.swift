import Foundation

extension PiCommand {
  private struct Payload: Encodable {
    let action: String
    var tracks: [String]?
    var position: Int?
    var replace: Bool?
    var seconds: Int?
    var request: String?
    var revision: String?
  }

  func encode(using state: PlayerState, requestID: UUID) throws -> Data {
    guard state.state != .offline else { throw SonoraError.offline }
    if state.foreign {
      guard case .play(_, _, true) = self else { throw SonoraError.foreignQueue }
    }
    guard !state.revision.isEmpty else { throw SonoraError.invalidRequest }
    let queue = state.queue.indices
    var body: Payload
    switch self {
    case .play(let tracks, let startAt, let replace):
      guard tracks.indices.contains(startAt) else { throw SonoraError.invalidRequest }
      body = Payload(
        action: "play", tracks: tracks, position: startAt, replace: replace ? true : nil)
    case .add(let tracks): body = Payload(action: "add", tracks: tracks)
    case .jump(let position): body = Payload(action: "jump", position: position)
    case .remove(let position): body = Payload(action: "remove", position: position)
    case .playNext(let position):
      guard queue.contains(state.position), position != state.position else {
        throw SonoraError.invalidRequest
      }
      body = Payload(action: "playNext", position: position)
    case .seek(let seconds):
      guard queue.contains(state.position), seconds >= 0,
        state.duration <= 0 || Double(seconds) <= state.duration
      else { throw SonoraError.invalidRequest }
      body = Payload(action: "seek", seconds: seconds)
    case .pause: body = Payload(action: "pause")
    case .resume: body = Payload(action: "resume")
    case .next: body = Payload(action: "next")
    case .previous: body = Payload(action: "previous")
    case .stop: body = Payload(action: "stop")
    }
    if let tracks = body.tracks {
      guard (1...300).contains(tracks.count), state.queue.count + tracks.count <= 2500,
        tracks.allSatisfy(SonoraClient.validID)
      else { throw SonoraError.invalidRequest }
    } else if let position = body.position, !queue.contains(position) {
      throw SonoraError.invalidRequest
    }
    body.revision = state.revision
    body.request = requestID.uuidString
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(body)
  }
}
