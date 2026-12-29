import Foundation
import XCTest

@testable import SonoraKit

private final class FixtureProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let url = request.url!
    guard url.path != "/stall" else { return }
    if url.path == "/redirect" {
      let target = URL(string: "https://other.invalid/private")!
      let response = HTTPURLResponse(
        url: url, statusCode: 302, httpVersion: nil,
        headerFields: ["Location": target.absoluteString])!
      client?.urlProtocol(
        self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("123".utf8))
    client?.urlProtocol(self, didLoad: Data("4".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

final class HTTPTests: XCTestCase {
  let http = HTTP(protocols: [FixtureProtocol.self])

  func testLimitsAndRange() async throws {
    var r = URLRequest(url: URL(string: "https://example.invalid/data")!)
    let reply = try await http.send(r, limit: 4)
    XCTAssertEqual(reply.data, Data("1234".utf8))
    await expect(.invalidResponse) { _ = try await http.send(r, limit: 3) }
    r.setValue("bytes=0-1", forHTTPHeaderField: "Range")
    await expect(.streamChanged) { _ = try await http.send(r, limit: 2) }
  }

  func testCancel() async throws {
    let r = URLRequest(url: URL(string: "https://example.invalid/stall")!)
    let task = Task { try await http.send(r, limit: 1) }
    try await Task.sleep(nanoseconds: 10_000_000)
    task.cancel()
    do {
      _ = try await task.value
      XCTFail()
    } catch is CancellationError {}
  }

  func testRedirectDoesNotReachOtherOrigin() async throws {
    let r = URLRequest(url: URL(string: "https://example.invalid/redirect")!)
    let reply = try await http.send(r, limit: 4)
    XCTAssertEqual(reply.http.statusCode, 302)
    XCTAssertEqual(reply.http.url?.host, "example.invalid")
  }
}
