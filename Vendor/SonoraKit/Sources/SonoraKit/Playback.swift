import AVFoundation
import ObjectiveC
import UniformTypeIdentifiers

extension SonoraClient {
  /// Creates an item for local playback. The app owns the player and audio session.
  @MainActor public func playerItem(for track: Track) async throws -> AVPlayerItem {
    let info = try await streamInfo(for: track)
    let loader = StreamLoader(client: self, info: info)
    let asset = AVURLAsset(url: URL(string: "sonorakit://audio/\(UUID().uuidString).flac")!)
    asset.resourceLoader.setDelegate(loader, queue: .main)
    // AVAssetResourceLoader holds its delegate weakly. Tie the delegate's
    // lifetime to the asset even if another AVPlayerItem reuses the asset.
    objc_setAssociatedObject(
      asset, Unmanaged.passUnretained(loader).toOpaque(), loader, .OBJC_ASSOCIATION_RETAIN_NONATOMIC
    )
    return AVPlayerItem(asset: asset)
  }
}

// All delegate callbacks and AVFoundation request mutations run on main.
// Networking and byte validation run on the client actor.
private final class StreamLoader: NSObject, AVAssetResourceLoaderDelegate {
  let client: SonoraClient
  let info: StreamInfo
  private var jobs: [ObjectIdentifier: Task<Void, Never>] = [:]

  init(client: SonoraClient, info: StreamInfo) {
    self.client = client
    self.info = info
  }

  func resourceLoader(
    _ loader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
  ) -> Bool {
    if let metadata = request.contentInformationRequest {
      metadata.contentType = UTType(filenameExtension: "flac")?.identifier ?? "org.xiph.flac"
      metadata.contentLength = info.size
      metadata.isByteRangeAccessSupported = true
    }
    guard let bytes = request.dataRequest else {
      request.finishLoading()
      return true
    }
    let id = ObjectIdentifier(request)
    jobs[id] = Task { @MainActor [weak self, client, info] in
      defer { self?.jobs[id] = nil }
      do {
        let start = bytes.requestedOffset
        guard start >= 0, start <= info.size else { throw SonoraError.invalidRange }
        let length =
          bytes.requestsAllDataToEndOfResource
          ? info.size - start : min(Int64(bytes.requestedLength), info.size - start)
        let end = start + length
        var offset = max(bytes.currentOffset, start)
        while offset < end {
          try Task.checkCancellation()
          let next = offset + min(512 * 1024, end - offset)
          let block = try await client.read(offset..<next, from: info)
          try Task.checkCancellation()
          guard !request.isCancelled else { return }
          bytes.respond(with: block)
          offset = next
        }
        if !request.isCancelled { request.finishLoading() }
      } catch {
        if !request.isCancelled { request.finishLoading(with: error) }
      }
    }
    return true
  }

  func resourceLoader(
    _ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest
  ) {
    jobs.removeValue(forKey: ObjectIdentifier(request))?.cancel()
  }

  deinit { for task in jobs.values { task.cancel() } }
}
