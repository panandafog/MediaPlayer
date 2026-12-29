import Foundation

/// A separate session for Sonora, with no ambient credentials or shared caches.
final class HTTP: Transport {
  private let session: URLSession

  init(protocols: [AnyClass]? = nil) {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.httpMaximumConnectionsPerHost = 3
    config.timeoutIntervalForRequest = 40
    config.timeoutIntervalForResource = 90
    if let protocols { config.protocolClasses = protocols }
    session = URLSession(configuration: config)
  }

  deinit { session.invalidateAndCancel() }

  func send(_ request: URLRequest, limit: Int) async throws -> Reply {
    let task = session.dataTask(with: request)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        task.delegate = Transfer(limit: limit, continuation: continuation)
        task.resume()
      }
    } onCancel: {
      task.cancel()
    }
  }
}

// URLSession serializes a task's callbacks on its delegate queue. Only the
// completion callback resumes the continuation, including on cancellation.
private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let limit: Int
  private let continuation: CheckedContinuation<Reply, Error>
  private var data = Data()
  private var failure: SonoraError?
  private var response: HTTPURLResponse?

  init(limit: Int, continuation: CheckedContinuation<Reply, Error>) {
    self.limit = limit
    self.continuation = continuation
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    self.response = response
    completionHandler(nil)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse else {
      failure = .invalidResponse
      completionHandler(.cancel)
      return
    }
    self.response = http
    if http.statusCode == 200 && dataTask.originalRequest?.value(forHTTPHeaderField: "Range") != nil
    {
      failure = .streamChanged
    } else if dataTask.originalRequest?.httpMethod != "HEAD" && http.expectedContentLength > limit
      && (200...299).contains(http.statusCode)
    {
      failure = .invalidResponse
    }
    completionHandler(failure == nil ? .allow : .cancel)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
    guard failure == nil, let response, (200...299).contains(response.statusCode) else { return }
    guard chunk.count <= limit - data.count else {
      failure = .invalidResponse
      dataTask.cancel()
      return
    }
    data.append(chunk)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let failure {
      continuation.resume(throwing: failure)
    } else if (error as? URLError)?.code == .cancelled {
      continuation.resume(throwing: CancellationError())
    } else if let error {
      continuation.resume(throwing: error)
    } else if let response {
      continuation.resume(returning: Reply(data: data, http: response))
    } else {
      continuation.resume(throwing: SonoraError.invalidResponse)
    }
  }
}
