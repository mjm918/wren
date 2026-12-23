import AVFoundation
import Foundation

/// Small jobs on finished recordings.
enum RecordingFiles {
  /// Length and size of a recording. Nil when it cannot be played.
  static func look(_ url: URL, _ then: @escaping (RecordingFacts?) -> Void) {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    asset.loadValuesAsynchronously(forKeys: ["duration", "tracks"]) {
      guard asset.statusOfValue(forKey: "duration", error: nil) == .loaded, asset.statusOfValue(forKey: "tracks", error: nil) == .loaded,
        let track = asset.tracks(withMediaType: .video).first, asset.duration.isNumeric
      else { return then(nil) }
      let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
      then(RecordingFacts(ms: Int(asset.duration.seconds * 1000), bytes: bytes, width: Int(track.naturalSize.width), height: Int(track.naturalSize.height)))
    }
  }

  /// Cuts a recording into videos of at most [most] bytes that each play by
  /// themselves. Nothing is encoded again. Used for a call in a chat, where
  /// each one becomes a message.
  static func split(_ url: URL, into folder: URL, most: Int, _ then: @escaping (Result<[URL], RecorderProblem>) -> Void) {
    look(url) { facts in
      guard let facts, facts.ms > 0 else { return then(.failure(RecorderProblem(message: "The recording could not be read."))) }
      cut(url, folder, facts, max(1, Int((Double(facts.bytes) / Double(most)).rounded(.up))), most, then)
    }
  }

  private static func cut(_ url: URL, _ folder: URL, _ facts: RecordingFacts, _ count: Int, _ most: Int, _ then: @escaping (Result<[URL], RecorderProblem>) -> Void) {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let each = Double(facts.ms) / 1000 / Double(count)
    var made: [URL] = []
    func one(_ i: Int) {
      if i == count { return then(.success(made)) }
      let out = folder.appendingPathComponent("video-\(i + 1).mp4")
      try? FileManager.default.removeItem(at: out)
      guard let job = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
        return then(.failure(RecorderProblem(message: "The recording could not be cut into parts.")))
      }
      job.outputURL = out
      job.outputFileType = .mp4
      job.shouldOptimizeForNetworkUse = true
      job.timeRange = CMTimeRange(start: CMTime(seconds: Double(i) * each, preferredTimescale: 6000), duration: CMTime(seconds: each, preferredTimescale: 6000))
      job.exportAsynchronously {
        guard job.status == .completed else { return then(.failure(RecorderProblem(message: "The recording could not be cut into parts."))) }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.intValue ?? 0
        if bytes > most {
          // Parts start at a whole picture, and those are some seconds apart.
          guard each > 10 else { return then(.failure(RecorderProblem(message: "The recording could not be cut into parts."))) }
          // A busy stretch is bigger than the rest: cut finer.
          for file in made + [out] { try? FileManager.default.removeItem(at: file) }
          return cut(url, folder, facts, count + max(1, count / 4), most, then)
        }
        made.append(out)
        one(i + 1)
      }
    }
    one(0)
  }
}
