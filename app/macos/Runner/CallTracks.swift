import AVFoundation
import CoreImage
import WebRTC
import flutter_webrtc

/// Takes pictures and sound straight from the call's own tracks, on this Mac,
/// after they were unlocked. It never looks at the screen or at Wren's window.
final class CallTracks {
  private let recorder: CallRecorder
  private var pictures: [String: (track: RTCVideoTrack, to: TrackPicture)] = [:]
  private var sounds: [String: (take: () -> Void, track: NSObject)] = [:]
  private var scene = CallScene()
  private var over = false
  private var again = false

  init(_ recorder: CallRecorder) { self.recorder = recorder }

  /// People and tracks come and go: joins the new ones, leaves the old ones.
  /// Called on the main thread.
  func follow(_ scene: CallScene) {
    guard !over else { return }
    self.scene = scene
    var missing = false

    let videos = scene.videoTracks
    for (id, had) in pictures where !videos.contains(id) {
      had.track.remove(had.to)
      pictures[id] = nil
    }
    for id in videos {
      guard let track = Self.video(id) else {
        missing = true
        continue
      }
      if let had = pictures[id] {
        if had.track.isEqual(track) { continue }
        had.track.remove(had.to)
      }
      let to = TrackPicture()
      track.add(to)
      pictures[id] = (track, to)
    }

    let mics = scene.micTracks
    for (id, had) in sounds where !mics.contains(id) {
      had.take()
      sounds[id] = nil
    }
    for id in mics {
      guard let track = Self.sound(id) else {
        missing = true
        continue
      }
      if let had = sounds[id] {
        if had.track.isEqual(track) { continue }
        had.take()
      }
      let to = TrackSound(id, recorder)
      if let mine = track as? LocalAudioTrack {
        mine.add(to)
        sounds[id] = ({ mine.remove(to) }, mine)
      } else if let theirs = track as? RTCAudioTrack {
        theirs.add(to)
        sounds[id] = ({ theirs.remove(to) }, theirs)
      }
    }
    recorder.show(scene, sources: pictures.mapValues { $0.to })

    // A track can be announced a moment before it is there.
    if missing, !again {
      again = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
        guard let self else { return }
        self.again = false
        self.follow(self.scene)
      }
    }
  }

  func letGo() {
    over = true
    for had in pictures.values { had.track.remove(had.to) }
    for had in sounds.values { had.take() }
    pictures = [:]
    sounds = [:]
  }

  private static func video(_ id: String) -> RTCVideoTrack? {
    let calls = FlutterWebRTCPlugin.sharedSingleton()
    if let mine = calls?.localTracks?[id] as? LocalVideoTrack { return mine.videoTrack }
    return calls?.remoteTrack(forId: id) as? RTCVideoTrack
  }

  private static func sound(_ id: String) -> NSObject? {
    let calls = FlutterWebRTCPlugin.sharedSingleton()
    if let mine = calls?.localTracks?[id] as? LocalAudioTrack { return mine }
    return calls?.remoteTrack(forId: id) as? RTCAudioTrack
  }
}

/// The sound of one person on its way into the mix.
private final class TrackSound: NSObject, RTCAudioRenderer {
  private let id: String
  private weak var recorder: CallRecorder?
  init(_ id: String, _ recorder: CallRecorder) {
    self.id = id
    self.recorder = recorder
  }

  func render(pcmBuffer: AVAudioPCMBuffer) {
    guard let recorder else { return }
    recorder.mixer.add(id, pcmBuffer, at: recorder.time)
  }
}

/// Keeps the newest picture of one track. It is only made ready for drawing
/// when it is drawn, so pictures nobody needs cost nothing.
private final class TrackPicture: NSObject, RTCVideoRenderer, PictureSource {
  private let lock = NSLock()
  private var frame: RTCVideoFrame?
  private var number = 0
  private var made: (image: CIImage, number: Int)?
  private var pool: CVPixelBufferPool?
  private var poolSize = CGSize.zero

  func setSize(_: CGSize) {}

  func renderFrame(_ frame: RTCVideoFrame?) {
    guard let frame else { return }
    lock.lock()
    self.frame = frame
    number += 1
    lock.unlock()
  }

  func newest() -> (image: CIImage, number: Int)? {
    lock.lock()
    let (frame, number) = (self.frame, self.number)
    lock.unlock()
    if let made, made.number == number { return made }
    guard let frame, let flat = image(frame) else { return made }
    let image: CIImage
    switch frame.rotation {
    case ._90: image = flat.oriented(.right)
    case ._180: image = flat.oriented(.down)
    case ._270: image = flat.oriented(.left)
    default: image = flat
    }
    made = (image, number)
    return made
  }

  private func image(_ frame: RTCVideoFrame) -> CIImage? {
    if let ready = frame.buffer as? RTCCVPixelBuffer {
      Self.mark(ready.pixelBuffer)
      let whole = CIImage(cvPixelBuffer: ready.pixelBuffer, options: [.colorSpace: NSNull()])
      guard ready.requiresCropping() else { return whole }
      let y = whole.extent.height - CGFloat(ready.cropY + ready.cropHeight)
      return whole
        .cropped(to: CGRect(x: CGFloat(ready.cropX), y: y, width: CGFloat(ready.cropWidth), height: CGFloat(ready.cropHeight)))
        .transformed(by: CGAffineTransform(translationX: -CGFloat(ready.cropX), y: -y))
    }
    let from = frame.buffer.toI420()
    guard let to = buffer(Int(from.width), Int(from.height)) else { return nil }
    CVPixelBufferLockBaseAddress(to, [])
    defer { CVPixelBufferUnlockBaseAddress(to, []) }
    guard let y = CVPixelBufferGetBaseAddressOfPlane(to, 0), let uv = CVPixelBufferGetBaseAddressOfPlane(to, 1) else { return nil }
    RTCYUVHelper.i420(
      toNV12: from.dataY, srcStrideY: from.strideY, srcU: from.dataU, srcStrideU: from.strideU, srcV: from.dataV, srcStrideV: from.strideV,
      dstY: y.assumingMemoryBound(to: UInt8.self), dstStrideY: Int32(CVPixelBufferGetBytesPerRowOfPlane(to, 0)),
      dstUV: uv.assumingMemoryBound(to: UInt8.self), dstStrideUV: Int32(CVPixelBufferGetBytesPerRowOfPlane(to, 1)),
      width: from.width, height: from.height)
    Self.mark(to)
    return CIImage(cvPixelBuffer: to, options: [.colorSpace: NSNull()])
  }

  /// Calls use the older colour rules unless a picture says something else.
  private static func mark(_ buffer: CVPixelBuffer) {
    guard CVPixelBufferIsPlanar(buffer), CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) == nil else { return }
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4, .shouldPropagate)
  }

  private func buffer(_ width: Int, _ height: Int) -> CVPixelBuffer? {
    let size = CGSize(width: width, height: height)
    if pool == nil || poolSize != size {
      poolSize = size
      pool = nil
      let kind: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        kCVPixelBufferMetalCompatibilityKey as String: true,
      ]
      CVPixelBufferPoolCreate(nil, nil, kind as CFDictionary, &pool)
    }
    guard let pool else { return nil }
    var out: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
    return out
  }
}
