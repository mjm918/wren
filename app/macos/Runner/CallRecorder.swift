import AVFoundation
import CoreImage
import Foundation

struct RecorderProblem: Error {
  let message: String
}

/// How long a video file is, and how big.
struct RecordingFacts {
  var ms = 0
  var bytes = 0
  var width = 0
  var height = 0

  var map: [String: Any] { ["ms": ms, "bytes": bytes, "width": width, "height": height] }
}

/// Writes one meeting into an mp4 file, live.
///
/// It gets a scene (who is there, what is shown), the newest pictures from
/// [sources] and everyone's sound through [mixer]. It knows nothing of the
/// call itself, so it can be checked with made-up pictures and sound.
final class CallRecorder {
  static let size = CGSize(width: 1920, height: 1080)

  /// Together at most about 490 MB for one hour. A quiet picture takes less.
  static let pictureBits = 1_000_000
  static let soundBits = 64_000

  /// People are drawn this often, a shown screen twice as often when it moves.
  private static let beat = 1.0 / 30

  private let queue = DispatchQueue(label: "wren.recorder", qos: .userInitiated)
  private let writer: AVAssetWriter
  private let video: AVAssetWriterInput
  private let audio: AVAssetWriterInput
  private let frames: AVAssetWriterInputPixelBufferAdaptor
  private let maker = CallPictureMaker(size: CallRecorder.size)
  private let words: CMAudioFormatDescription
  private let url: URL
  let mixer = CallSoundMixer()

  private var scene = CallScene()
  private var sources: [String: PictureSource] = [:]
  private var timer: DispatchSourceTimer?
  private var began = 0.0
  private var beats = 0
  private var seen: [String: Int] = [:]
  private var sceneIsNew = true
  private var lastPicture = -1.0
  private var waiting: [Float] = []
  private var soundAt = 0
  private var done = false
  private var activity: NSObjectProtocol?

  /// Called once, on any thread, when writing broke down (the disk is full).
  /// What was written until then stays in the file.
  var onProblem: ((String) -> Void)?

  /// Seconds since the recording began.
  var time: Double { CACurrentMediaTime() - began }

  init(url: URL) throws {
    self.url = url
    try? FileManager.default.removeItem(at: url)
    writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    // Written in pieces: after a crash everything up to the last few seconds
    // is still there.
    writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)

    video = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: Int(Self.size.width),
        AVVideoHeightKey: Int(Self.size.height),
        AVVideoColorPropertiesKey: [
          AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
          AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
          AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey: Self.pictureBits,
          AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
          AVVideoExpectedSourceFrameRateKey: 15,
          AVVideoMaxKeyFrameIntervalDurationKey: 5,
          // Pictures come unevenly in a call. With reordering, the writer
          // then breaks down (-16341) when it closes a piece of the file.
          AVVideoAllowFrameReorderingKey: false,
        ],
      ])
    video.expectsMediaDataInRealTime = true
    audio = AVAssetWriterInput(
      mediaType: .audio,
      outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: CallSoundMixer.rate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: Self.soundBits,
      ])
    audio.expectsMediaDataInRealTime = true
    frames = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: video,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferWidthKey as String: Int(Self.size.width),
        kCVPixelBufferHeightKey as String: Int(Self.size.height),
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        kCVPixelBufferMetalCompatibilityKey as String: true,
      ])

    var kind = AudioStreamBasicDescription(
      mSampleRate: CallSoundMixer.rate, mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    var made: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &kind, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &made)
    guard let made else { throw RecorderProblem(message: "Could not set up the sound of the recording.") }
    words = made

    guard writer.canAdd(video), writer.canAdd(audio) else { throw RecorderProblem(message: "This Mac could not start the recording.") }
    writer.add(video)
    writer.add(audio)
  }

  func start() throws {
    guard writer.startWriting() else {
      throw RecorderProblem(message: writer.error.map(Self.plain) ?? "This Mac could not start the recording.")
    }
    writer.startSession(atSourceTime: .zero)
    began = CACurrentMediaTime()
    // The Mac stays awake and Wren is not slowed down behind other windows.
    activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now(), repeating: Self.beat, leeway: .milliseconds(4))
    timer.setEventHandler { [weak self] in self?.tick() }
    self.timer = timer
    timer.resume()
  }

  /// A new scene, and where the pictures of its tracks come from.
  func show(_ scene: CallScene, sources: [String: PictureSource]) {
    mixer.setOpen(scene.openMics)
    queue.async {
      if self.scene != scene { self.sceneIsNew = true }
      self.scene = scene
      self.sources = sources
      self.seen = self.seen.filter { sources[$0.key] != nil }
    }
  }

  private func tick() {
    guard !done else { return }
    guard writer.status == .writing else { return breakDown() }
    beats += 1
    let now = time
    writeSound(until: now - CallSoundMixer.delay)

    var moved = false
    for screen in scene.screens where isNew(screen.track) { moved = true }
    if beats % 2 == 0 {
      for person in scene.people { if let track = person.video, isNew(track) { moved = true } }
    }
    // When nothing changes, one picture a second is enough.
    if moved || sceneIsNew || now - lastPicture >= 1 { writePicture(at: now) }
  }

  private func isNew(_ track: String) -> Bool {
    guard let number = sources[track]?.newest()?.number else { return false }
    return seen[track] != number
  }

  private func writePicture(at now: Double) {
    guard video.isReadyForMoreMediaData, let pool = frames.pixelBufferPool else { return }
    var made: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made else { return }
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    autoreleasepool {
      for (track, source) in sources { if let number = source.newest()?.number { seen[track] = number } }
      maker.draw(scene, sources: sources, into: buffer)
    }
    let at = CMTime(seconds: max(0, now), preferredTimescale: 6000)
    if frames.append(buffer, withPresentationTime: at) {
      lastPicture = now
      sceneIsNew = false
    }
  }

  private func writeSound(until time: Double) {
    if let more = mixer.take(until: time) { waiting += more }
    guard !waiting.isEmpty, audio.isReadyForMoreMediaData else { return }
    let count = waiting.count
    var block: CMBlockBuffer?
    let bytes = count * 4
    guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block) == noErr, let block else { return }
    guard waiting.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }) == noErr else { return }
    var sample: CMSampleBuffer?
    let at = CMTime(value: CMTimeValue(soundAt), timescale: CMTimeScale(CallSoundMixer.rate))
    guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: words, sampleCount: count, presentationTimeStamp: at, packetDescriptions: nil, sampleBufferOut: &sample) == noErr, let sample else { return }
    if audio.append(sample) {
      soundAt += count
      waiting.removeAll(keepingCapacity: true)
    }
  }

  private func breakDown() {
    done = true
    timer?.cancel()
    rest()
    onProblem?(writer.error.map(Self.plain) ?? "The recording stopped by itself.")
  }

  private func rest() {
    if let activity { ProcessInfo.processInfo.endActivity(activity) }
    activity = nil
    sources = [:]
  }

  /// Finishes the file.
  func stop(_ then: @escaping (Result<RecordingFacts, RecorderProblem>) -> Void) {
    queue.async {
      self.timer?.cancel()
      let broken = self.done || self.writer.status != .writing
      let end = self.time
      if !broken {
        self.writePicture(at: end)
        self.writeSound(until: end)
      }
      self.done = true
      self.rest()
      if broken {
        // The pieces written before it broke can still be used.
        self.answer(then)
        return
      }
      self.video.markAsFinished()
      self.audio.markAsFinished()
      self.writer.endSession(atSourceTime: CMTime(seconds: end, preferredTimescale: 6000))
      self.writer.finishWriting { self.answer(then) }
    }
  }

  private func answer(_ then: @escaping (Result<RecordingFacts, RecorderProblem>) -> Void) {
    RecordingFiles.look(url) { facts in
      if let facts, facts.ms > 0 {
        then(.success(facts))
      } else {
        then(.failure(RecorderProblem(message: self.writer.error.map(Self.plain) ?? "The recording could not be finished.")))
      }
    }
  }

  static func plain(_ error: Error) -> String {
    let e = error as NSError
    NSLog("Wren recording: %@", e)
    if e.domain == AVFoundationErrorDomain, e.code == AVError.diskFull.rawValue { return "The recording stopped because the disk is full." }
    if let under = e.userInfo[NSUnderlyingErrorKey] as? NSError, under.domain == NSPOSIXErrorDomain, under.code == Int(ENOSPC) { return "The recording stopped because the disk is full." }
    return "The recording stopped by itself."
  }
}
