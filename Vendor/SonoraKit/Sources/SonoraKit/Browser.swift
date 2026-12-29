import AuthenticationServices

extension SonoraClient {
  /// Presents Clavis ID in the system authentication session. Keep the window
  /// and this client alive until the call completes.
  @MainActor public func signIn(presenting anchor: ASPresentationAnchor) async throws {
    let browser = Browser(anchor: anchor)
    try await login { url in try await browser.open(url) }
  }
}

@MainActor
private final class Browser: NSObject, ASWebAuthenticationPresentationContextProviding {
  private let anchor: ASPresentationAnchor
  private var session: ASWebAuthenticationSession?
  private var pending: CheckedContinuation<URL, Error>?

  init(anchor: ASPresentationAnchor) { self.anchor = anchor }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    anchor
  }

  func open(_ url: URL) async throws -> URL {
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        pending = continuation
        let browser = ASWebAuthenticationSession(url: url, callbackURLScheme: "me.mlnn.music") {
          [weak self] url, error in
          Task { @MainActor in
            if let url {
              self?.finish(.success(url))
            } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
              self?.finish(.failure(CancellationError()))
            } else {
              self?.finish(.failure(SonoraError.browserUnavailable))
            }
          }
        }
        browser.presentationContextProvider = self
        browser.prefersEphemeralWebBrowserSession = true
        session = browser
        if !browser.start() { finish(.failure(SonoraError.browserUnavailable)) }
      }
    } onCancel: {
      Task { @MainActor in
        self.session?.cancel()
        self.finish(.failure(CancellationError()))
      }
    }
  }

  private func finish(_ result: Result<URL, Error>) {
    let continuation = pending
    pending = nil
    session = nil
    continuation?.resume(with: result)
  }
}
