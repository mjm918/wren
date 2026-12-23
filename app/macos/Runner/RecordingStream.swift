import AVFoundation
import Foundation

/// Feeds a recording to the player while its parts are still being fetched.
///
/// The team's server keeps a recording in locked parts of one size. The
/// player asks for the bytes it needs; the parts they are in are fetched (and
/// unlocked) then, so playing starts early and jumping ahead works.
final class RecordingStream: NSObject, AVAssetResourceLoaderDelegate {
  private let bytes: Int
  private let part: Int
  private let fetch: (Int, @escaping (String?) -> Void) -> Void
  private let queue = DispatchQueue(label: "wren.recording.stream", qos: .userInitiated)
  private var files: [Int: FileHandle] = [:]
  private var asked = Set<Int>()
  private var waiting: [AVAssetResourceLoadingRequest] = []
  let asset: AVURLAsset

  /// [fetch] gets the number of a part and answers with the file it is in, or
  /// nil when it could not be fetched. It is called on the main thread.
  init(bytes: Int, part: Int, fetch: @escaping (Int, @escaping (String?) -> Void) -> Void) {
    self.bytes = bytes
    self.part = max(1, part)
    self.fetch = fetch
    asset = AVURLAsset(url: URL(string: "wren-recording://team/recording.mp4")!)
    super.init()
    asset.resourceLoader.setDelegate(self, queue: queue)
  }

  func resourceLoader(_: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
    if let info = request.contentInformationRequest {
      info.contentType = AVFileType.mp4.rawValue
      info.contentLength = Int64(bytes)
      info.isByteRangeAccessSupported = true
    }
    waiting.append(request)
    serve(request)
    return true
  }

  func resourceLoader(_: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
    waiting.removeAll { $0 === request }
  }

  private func serve(_ request: AVAssetResourceLoadingRequest) {
    guard waiting.contains(where: { $0 === request }) else { return }
    guard let want = request.dataRequest else { return finish(request) }
    let end = want.requestsAllDataToEndOfResource ? bytes : min(bytes, Int(want.requestedOffset) + want.requestedLength)
    let at = Int(want.currentOffset)
    if at >= end { return finish(request) }
    let number = at / part
    guard let file = files[number] else { return ask(number) }
    let count = min(512 * 1024, end - at, (number + 1) * part - at)
    do {
      try file.seek(toOffset: UInt64(at - number * part))
      guard let data = try file.read(upToCount: count), !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
      want.respond(with: data)
    } catch {
      waiting.removeAll { $0 === request }
      request.finishLoading(with: error)
      return
    }
    // The next part is fetched before it is needed.
    if (number + 1) * part < bytes { ask(number + 1) }
    // In small steps, so a request the player gave up on ends at once.
    queue.async { [weak self] in self?.serve(request) }
  }

  private func finish(_ request: AVAssetResourceLoadingRequest) {
    waiting.removeAll { $0 === request }
    request.finishLoading()
  }

  private func ask(_ number: Int) {
    guard files[number] == nil, asked.insert(number).inserted else { return }
    DispatchQueue.main.async { [weak self] in
      self?.fetch(number) { path in self?.queue.async { self?.got(number, path) } }
    }
  }

  private func got(_ number: Int, _ path: String?) {
    asked.remove(number)
    if let path, let file = FileHandle(forReadingAtPath: path) {
      files[number] = file
    } else {
      // Only who needs this part fails. Asking again tries again.
      for request in waiting where (request.dataRequest.map { Int($0.currentOffset) / part }) == number {
        waiting.removeAll { $0 === request }
        request.finishLoading(with: URLError(.cannotLoadFromNetwork))
      }
    }
    for request in waiting { serve(request) }
  }

  func close() {
    queue.async {
      for request in self.waiting { request.finishLoading(with: URLError(.cancelled)) }
      self.waiting = []
      for file in self.files.values { try? file.close() }
      self.files = [:]
    }
  }
}
