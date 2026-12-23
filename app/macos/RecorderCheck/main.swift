// Checks the recorder without a call: made-up people, a made-up screen and
// made-up sound go in, a real mp4 comes out, and is read back.
//
//   macos/RecorderCheck/run.sh /some/folder
//
// Takes about a minute. Leaves the video and some pictures of it in the
// folder, to look at by eye.
import AVFoundation
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let mode = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "all"

var bad = 0
func check(_ ok: Bool, _ what: String) {
  print(ok ? "  ok    \(what)" : "  WRONG \(what)")
  if !ok { bad += 1 }
}

/// A picture that moves [speed] times a second.
final class MadeUp: PictureSource {
  let size: CGSize, speed: Double, colour: NSColor, screen: Bool
  private var last: (CIImage, Int)?
  init(_ w: Int, _ h: Int, speed: Double, _ colour: NSColor, screen: Bool = false) {
    size = CGSize(width: w, height: h)
    self.speed = speed
    self.colour = colour
    self.screen = screen
  }

  func newest() -> (image: CIImage, number: Int)? {
    let number = Int(CACurrentMediaTime() * speed)
    if let last, last.1 == number { return (last.0, last.1) }
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    CVPixelBufferLockBaseAddress(buffer!, [])
    let g = CGContext(data: CVPixelBufferGetBaseAddress(buffer!), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    g.setFillColor(colour.cgColor)
    g.fill(CGRect(origin: .zero, size: size))
    let x = CGFloat(number % 60) / 60 * size.width
    if screen {
      NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
      for i in 0..<28 {
        NSAttributedString(string: "Line \(i + 1): small words on a shown screen must stay easy to read.", attributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black]).draw(at: CGPoint(x: 80, y: size.height - 90 - CGFloat(i) * 44))
      }
      NSGraphicsContext.current = nil
      g.setFillColor(NSColor.systemBlue.cgColor)
      g.fill(CGRect(x: x, y: 20, width: 60, height: 30))
    } else {
      g.setFillColor(NSColor(srgbRed: 0.95, green: 0.8, blue: 0.7, alpha: 1).cgColor)
      g.fillEllipse(in: CGRect(x: size.width / 2 - size.height * 0.2 + sin(Double(number) / 8) * 40, y: size.height * 0.3, width: size.height * 0.4, height: size.height * 0.5))
    }
    CVPixelBufferUnlockBaseAddress(buffer!, [])
    last = (CIImage(cvPixelBuffer: buffer!, options: [.colorSpace: NSNull()]), number)
    return (last!.0, number)
  }
}

/// A small picture that comes at any odd moment, like over a busy network.
final class Uneven: PictureSource {
  private var next = 0.0
  private var last: (CIImage, Int) = (CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 180)), 0)
  func newest() -> (image: CIImage, number: Int)? {
    let now = CACurrentMediaTime()
    if now >= next {
      next = now + (Int.random(in: 0..<10) == 0 ? Double.random(in: 0.3...1.4) : Double.random(in: 0.01...0.14))
      last.1 += 1
    }
    return last
  }
}

/// Plays a tone into the mixer in pieces of 10 ms, like a call does.
final class Tone {
  private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tone"))
  private var at = 0
  private let began = CACurrentMediaTime()
  init(_ id: String, _ hz: Double, _ format: AVAudioFormat, _ recorder: CallRecorder) {
    let step = Int(format.sampleRate / 100)
    timer.schedule(deadline: .now(), repeating: 0.01, leeway: .milliseconds(3))
    timer.setEventHandler { [self] in
      while Double(at) / format.sampleRate < CACurrentMediaTime() - began {
        let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(step))!
        piece.frameLength = AVAudioFrameCount(step)
        let channels = Int(format.channelCount)
        for i in 0..<step {
          let v = 0.3 * sin(2 * .pi * hz * Double(at + i) / format.sampleRate)
          for c in 0..<channels {
            if let f = piece.floatChannelData { f[c][i] = Float(v) }
            if let s = piece.int16ChannelData { s[c][i] = Int16(v * 32767) }
          }
        }
        at += step
        recorder.mixer.add(id, piece, at: recorder.time)
      }
    }
    timer.resume()
  }
  func stop() { timer.cancel() }
}

func wait(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

func person(_ id: String, _ name: String, _ color: UInt32, video: Bool, mic: Bool, speaking: Bool = false) -> CallScene.Person {
  let parts = name.split(separator: " ")
  return .init(id: id, name: name, initials: parts.map { String($0.prefix(1)) }.joined(), color: color, video: video ? "\(id)-cam" : nil, mic: "\(id)-mic", micOn: mic, speaking: speaking)
}

func record(to url: URL, crash: Bool) throws -> CallRecorder {
  let r = try CallRecorder(url: url)
  let sources: [String: PictureSource] = [
    "aina-cam": MadeUp(1280, 720, speed: 25, NSColor(srgbRed: 0.18, green: 0.45, blue: 0.35, alpha: 1)),
    "mei-cam": MadeUp(480, 640, speed: 15, NSColor(srgbRed: 0.45, green: 0.3, blue: 0.55, alpha: 1)),
    "screen": MadeUp(2560, 1440, speed: 15, .white, screen: true),
  ]
  let mono = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: false)!
  let stereo = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false)!
  let aina = person("aina", "Aina Rahman", 0xFF2F_74E6, video: true, mic: true, speaking: true)
  let mei = person("mei", "Mei Tan", 0xFF2A_9A62, video: true, mic: true)
  let sam = person("sam", "Sam Lee (guest)", 0xFFD9_603F, video: false, mic: false)

  try r.start()
  let a = Tone("aina-mic", 440, mono, r)
  // 0 to 4 s: Aina and Sam, only Aina is heard.
  r.show(CallScene(people: [aina, sam]), sources: sources)
  wait(4)
  // 4 to 8 s: Mei comes in with a phone, and is heard too. A screen is shown.
  let m = Tone("mei-mic", 1000, stereo, r)
  r.show(CallScene(people: [aina, mei, sam], screens: [.init(track: "screen", label: "Aina's screen")]), sources: sources)
  wait(4)
  if crash { kill(getpid(), SIGKILL) }
  // 8 to 11 s: the screen goes, Aina switches her microphone off, but sound of
  // hers still arrives. It must not be in the recording.
  var quiet = aina
  quiet.micOn = false
  quiet.speaking = false
  r.show(CallScene(people: [quiet, mei]), sources: sources)
  wait(3)
  a.stop()
  m.stop()
  return r
}

/// How loud [hz] is in the sound between two moments.
func loud(_ hz: Double, _ s: [Float], _ from: Double, _ to: Double) -> Double {
  let part = s[Int(from * 48_000)..<min(s.count, Int(to * 48_000))]
  var x = 0.0
  var y = 0.0
  for (i, v) in part.enumerated() {
    let w = 2 * .pi * hz * Double(i) / 48_000
    x += Double(v) * cos(w)
    y += Double(v) * sin(w)
  }
  return 2 * (x * x + y * y).squareRoot() / Double(part.count)
}

func soundOf(_ url: URL) throws -> [Float] {
  let asset = AVURLAsset(url: url)
  let reader = try AVAssetReader(asset: asset)
  let out = AVAssetReaderTrackOutput(track: asset.tracks(withMediaType: .audio)[0], outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
  reader.add(out)
  reader.startReading()
  var all: [Float] = []
  while let s = out.copyNextSampleBuffer() {
    guard let block = CMSampleBufferGetDataBuffer(s) else { continue }
    let n = CMBlockBufferGetDataLength(block) / 4
    var part = [Float](repeating: 0, count: n)
    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 4, destination: &part)
    all += part
  }
  return all
}

func picture(_ url: URL, at: Double, name: String) throws -> NSBitmapImageRep {
  let maker = AVAssetImageGenerator(asset: AVURLAsset(url: url))
  maker.requestedTimeToleranceBefore = .zero
  maker.requestedTimeToleranceAfter = CMTime(seconds: 1.2, preferredTimescale: 600)
  let rep = NSBitmapImageRep(cgImage: try maker.copyCGImage(at: CMTime(seconds: at, preferredTimescale: 600), actualTime: nil))
  try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
  return rep
}

func look(_ url: URL) -> RecordingFacts? {
  var facts: RecordingFacts?
  let ready = DispatchSemaphore(value: 0)
  RecordingFiles.look(url) {
    facts = $0
    ready.signal()
  }
  ready.wait()
  return facts
}

let file = folder.appendingPathComponent("check.mp4")
let broken = folder.appendingPathComponent("crash.mp4")

if mode == "crash" {
  _ = try record(to: broken, crash: true)
}

print("Places on the picture")
let size = CallRecorder.size
for people in [1, 2, 3, 4, 7, 9, 16, 40] {
  for screens in [0, 1, 2] {
    let l = CallLayout(people: people, screens: screens, size: size)
    let tiles = l.people + l.screens
    let inside = tiles.allSatisfy { CGRect(origin: .zero, size: size).contains($0) }
    var apart = true
    for i in tiles.indices { for j in tiles.indices where j > i { if tiles[i].intersects(tiles[j]) { apart = false } } }
    let counted = l.people.count - (l.more > 0 ? 1 : 0) + l.more == people
    if !(inside && apart && counted && l.screens.count == screens) { check(false, "\(people) people, \(screens) screens: inside \(inside), apart \(apart), counted \(counted)") }
  }
}
check(true, "every tile is inside and none lie over each other")

print("Recording 11 seconds")
let cpu = { () -> Double in
  var u = rusage()
  getrusage(RUSAGE_SELF, &u)
  return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
}
let before = cpu()
let recorder = try record(to: file, crash: false)
print(String(format: "  the whole check used %.0f%% of one core while recording (made-up pictures included)", (cpu() - before) / 11 * 100))
var result: Result<RecordingFacts, RecorderProblem>?
recorder.stop { r in DispatchQueue.main.async { result = r } }
while result == nil { wait(0.05) }
let facts = try result!.get()
check(abs(facts.ms - 11_000) < 400, "it is 11 seconds long (\(facts.ms) ms)")
check(facts.width == 1920 && facts.height == 1080, "1920 x 1080")
check(facts.bytes > 100_000, "\(facts.bytes / 1000) kB")

let sound = try soundOf(file)
check(abs(Double(sound.count) / 48_000 - 11) < 0.5, "the sound is as long as the picture")
func heard(_ hz: Double, _ from: Double, _ to: Double) -> Double { loud(hz, sound, from, to) }
check(heard(440, 1, 3.5) > 0.2, "Aina is heard at first")
check(heard(1000, 1, 3.5) < 0.01, "Mei is not there yet")
check(heard(440, 5, 7.5) > 0.2 && heard(1000, 5, 7.5) > 0.2, "both are heard together")
check(heard(440, 8.8, 10.5) < 0.01, "Aina is quiet when her microphone is off")
check(heard(1000, 8.8, 10.5) > 0.2, "Mei goes on")
let holes = stride(from: 48_000, to: 48_000 * 3, by: 480).filter { i in !sound[i..<(i + 480)].contains { abs($0) > 0.1 } }
check(holes.isEmpty, "no holes in the sound (\(holes.count))")

let first = try picture(file, at: 2, name: "1-people.png")
_ = try picture(file, at: 6.5, name: "2-screen.png")
_ = try picture(file, at: 10, name: "3-later.png")
// Aina's green wall must come out in its own colour.
let wall = first.colorAt(x: 120, y: 400)!
check(abs(wall.redComponent - 0.18) < 0.04 && abs(wall.greenComponent - 0.45) < 0.04 && abs(wall.blueComponent - 0.35) < 0.04, String(format: "colours stay the same (%.2f %.2f %.2f)", wall.redComponent, wall.greenComponent, wall.blueComponent))

print("Six recordings of 16 seconds, with pictures that come unevenly")
var broke = 0
var uneven: [CallRecorder] = []
for i in 0..<6 {
  let r = try CallRecorder(url: folder.appendingPathComponent("uneven-\(i).mp4"))
  r.onProblem = { _ in DispatchQueue.main.async { broke += 1 } }
  try r.start()
  r.show(CallScene(people: [person("aina", "Aina Rahman", 0xFF2F_74E6, video: true, mic: true)]), sources: ["aina-cam": Uneven()])
  uneven.append(r)
}
wait(16)
var lengths: [Int] = []
for r in uneven { r.stop { x in DispatchQueue.main.async { lengths.append((try? x.get().ms) ?? 0) } } }
while lengths.count < 6 { wait(0.05) }
check(broke == 0 && lengths.allSatisfy { abs($0 - 16_000) < 800 }, "none broke down (\(broke) did, \(lengths) ms)")
for i in 0..<6 { try? FileManager.default.removeItem(at: folder.appendingPathComponent("uneven-\(i).mp4")) }

print("Cutting it for a chat")
var parts: Result<[URL], RecorderProblem>?
RecordingFiles.split(file, into: folder, most: facts.bytes * 3 / 4) { r in DispatchQueue.main.async { parts = r } }
while parts == nil { wait(0.05) }
let cut = try parts!.get()
let sizes = cut.map { look($0) }
check(cut.count >= 2 && sizes.allSatisfy { ($0?.bytes ?? .max) <= facts.bytes * 3 / 4 }, "\(cut.count) parts, each small enough")
check(abs(sizes.compactMap { $0?.ms }.reduce(0, +) - facts.ms) < 1500, "together as long as the whole (\(sizes.compactMap { $0?.ms }))")

print("Playing it from parts, like from the team's server")
let part = 64 * 1024
let whole = try Data(contentsOf: file)
var fetched: [Int] = []
let stream = RecordingStream(bytes: whole.count, part: part) { number, got in
  fetched.append(number)
  DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
    let piece = folder.appendingPathComponent("part-\(number).bin")
    try? whole[(number * part)..<min(whole.count, (number + 1) * part)].write(to: piece)
    got(piece.path)
  }
}
var frame: (CGImage, Double)?
var over = false
let maker = AVAssetImageGenerator(asset: stream.asset)
maker.requestedTimeToleranceBefore = .zero
maker.requestedTimeToleranceAfter = CMTime(seconds: 1.2, preferredTimescale: 600)
stream.asset.loadValuesAsynchronously(forKeys: ["duration", "tracks"]) {
  maker.generateCGImagesAsynchronously(forTimes: [NSValue(time: CMTime(seconds: 6.5, preferredTimescale: 600))]) { _, image, _, _, _ in
    DispatchQueue.main.async {
      if let image { frame = (image, stream.asset.duration.seconds) }
      over = true
    }
  }
}
let last = Date(timeIntervalSinceNow: 20)
while !over, Date() < last { wait(0.05) }
check(frame.map { abs($0.1 - 11) < 0.5 && $0.0.width == 1920 } ?? false, "a picture from the middle, and the right length")
check(!fetched.isEmpty && Set(fetched).count == fetched.count, "each part is fetched once (\(fetched.count) of \((whole.count + part - 1) / part))")
stream.close()
wait(0.2)
for number in fetched { try? FileManager.default.removeItem(at: folder.appendingPathComponent("part-\(number).bin")) }

print("After a crash")
let again = Process()
again.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
again.arguments = [folder.path, "crash"]
again.standardOutput = FileHandle.nullDevice
try again.run()
again.waitUntilExit()
check(again.terminationReason == .uncaughtSignal, "it was killed in the middle")
let saved = look(broken)
check((saved?.ms ?? 0) >= 4000, "what was recorded can still be played (\(saved?.ms ?? 0) of 8000 ms)")

print(bad == 0 ? "All good." : "\(bad) wrong.")
exit(bad == 0 ? 0 : 1)
