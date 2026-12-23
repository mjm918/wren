import AVFoundation
import Foundation

/// Mixes the sound of everyone in a call into one track.
///
/// Sound comes in small pieces from many threads. Each piece is laid down at
/// the moment it arrived, and the mix is taken out a little later, when all
/// pieces for that moment are there.
final class CallSoundMixer {
  static let rate = 48_000.0

  /// How far the mix runs behind, so late pieces still get in.
  static let delay = 0.25

  /// A person's pieces follow each other without a gap. Only when their own
  /// clock is this far off, they are laid down anew.
  private static let slack = Int(rate * 0.08)
  private static let room = Int(rate * 12)

  private final class Voice {
    var next = Int.min
    var converter: AVAudioConverter?
    var from: AVAudioFormat?
  }

  private let lock = NSLock()
  private var mix = [Float](repeating: 0, count: room)
  private var voices: [String: Voice] = [:]
  private var open: Set<String> = []

  /// Everything before this sample is out already.
  private(set) var taken = 0
  private let plain = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!

  /// Whose sound counts. Everyone else is quiet, whatever arrives.
  func setOpen(_ ids: Set<String>) {
    lock.lock()
    defer { lock.unlock() }
    open = ids
    for id in voices.keys where !ids.contains(id) { voices[id] = nil }
  }

  /// [time] is in seconds since the recording began, when [piece] arrived.
  func add(_ id: String, _ piece: AVAudioPCMBuffer, at time: Double) {
    lock.lock()
    defer { lock.unlock() }
    guard open.contains(id) else { return }
    let voice = voices[id] ?? Voice()
    voices[id] = voice
    guard let sound = oneChannel(piece, voice), let from = sound.floatChannelData?[0] else { return }
    var count = Int(sound.frameLength)
    guard count > 0 else { return }

    let due = Int(time * Self.rate) - count
    if voice.next == Int.min || due - voice.next > Self.slack {
      voice.next = due
    } else if voice.next - due > Self.slack {
      // Too much at once: this piece is dropped to get back in time.
      return
    }
    var at = voice.next
    voice.next += count
    var skip = 0
    if at < taken {
      skip = min(count, taken - at)
      at += skip
      count -= skip
    }
    count = min(count, taken + Self.room - at)
    guard count > 0 else { return }
    for i in 0..<count { mix[(at + i) % Self.room] += from[skip + i] }
  }

  /// The mix up to [time], or nil when there is nothing new.
  func take(until time: Double) -> [Float]? {
    lock.lock()
    defer { lock.unlock() }
    let count = min(Int(time * Self.rate) - taken, Self.room)
    guard count > 0 else { return nil }
    var out = [Float](repeating: 0, count: count)
    for i in 0..<count {
      let spot = (taken + i) % Self.room
      out[i] = Self.soft(mix[spot])
      mix[spot] = 0
    }
    taken += count
    return out
  }

  /// Many people at once can be louder than a file can hold. The top is bent
  /// instead of cut, so it does not crackle.
  static func soft(_ x: Float) -> Float {
    let a = abs(x)
    guard a > 0.8 else { return x }
    return (x < 0 ? -1 : 1) * (0.8 + 0.2 * tanhf((a - 0.8) / 0.2))
  }

  /// Any kind of sound as one channel at 48 kHz.
  private func oneChannel(_ piece: AVAudioPCMBuffer, _ voice: Voice) -> AVAudioPCMBuffer? {
    let count = Int(piece.frameLength)
    let channels = Int(piece.format.channelCount)
    let speed = piece.format.sampleRate
    guard count > 0, channels > 0, speed > 0,
      let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: speed, channels: 1, interleaved: false),
      let one = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(count)), let to = one.floatChannelData?[0]
    else { return nil }
    one.frameLength = AVAudioFrameCount(count)
    let packed = piece.format.isInterleaved
    let share = 1 / Float(channels)
    for i in 0..<count {
      var sum: Float = 0
      for c in 0..<channels {
        let spot = packed ? i * channels + c : i
        let line = packed ? 0 : c
        if let f = piece.floatChannelData {
          sum += f[line][spot]
        } else if let s = piece.int16ChannelData {
          sum += Float(s[line][spot]) / 32768
        }
      }
      to[i] = sum * share
    }
    if speed == Self.rate { return one }

    if voice.converter == nil || voice.from != from {
      voice.converter = AVAudioConverter(from: from, to: plain)
      voice.from = from
    }
    guard let converter = voice.converter,
      let out = AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: AVAudioFrameCount(Double(count) * Self.rate / speed) + 64)
    else { return nil }
    var given = false
    var problem: NSError?
    let state = converter.convert(to: out, error: &problem) { _, status in
      if given {
        status.pointee = .noDataNow
        return nil
      }
      given = true
      status.pointee = .haveData
      return one
    }
    return state == .error ? nil : out
  }
}
