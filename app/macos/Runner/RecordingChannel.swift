import Cocoa
import FlutterMacOS

/// Joins the recorder and the player to the app (`lib/features/meetings/recording`).
final class RecordingChannel {
  private static var shared: RecordingChannel?

  static func register(_ messenger: FlutterBinaryMessenger) {
    shared = RecordingChannel(messenger)
  }

  private let channel: FlutterMethodChannel
  private var recorder: CallRecorder?
  private var tracks: CallTracks?

  private init(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "wren/recording", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let path = args["path"] as? String ?? ""
    let scene = CallScene(args["scene"] as? [String: Any] ?? [:])
    func answer(_ value: Any?) { DispatchQueue.main.async { result(value) } }
    func wrong(_ words: String) -> FlutterError { FlutterError(code: "recording", message: words, details: nil) }

    switch call.method {
    case "start":
      letGo()
      do {
        let recorder = try CallRecorder(url: URL(fileURLWithPath: path))
        recorder.onProblem = { [weak self] words in
          DispatchQueue.main.async { self?.channel.invokeMethod("problem", arguments: words) }
        }
        try recorder.start()
        self.recorder = recorder
        tracks = CallTracks(recorder)
        tracks?.follow(scene)
        result(nil)
      } catch let e as RecorderProblem {
        result(wrong(e.message))
      } catch {
        result(wrong(CallRecorder.plain(error)))
      }

    case "scene":
      tracks?.follow(scene)
      result(nil)

    case "stop":
      guard let recorder else { return result(wrong("Nothing is being recorded.")) }
      letGo()
      recorder.stop { done in
        switch done {
        case .success(let facts): answer(facts.map)
        case .failure(let e): answer(wrong(e.message))
        }
      }

    case "look":
      RecordingFiles.look(URL(fileURLWithPath: path)) { answer($0?.map) }

    case "split":
      RecordingFiles.split(URL(fileURLWithPath: path), into: URL(fileURLWithPath: args["folder"] as? String ?? ""), most: args["most"] as? Int ?? 0) { done in
        switch done {
        case .success(let files): answer(files.map(\.path))
        case .failure(let e): answer(wrong(e.message))
        }
      }

    case "play":
      let id = args["id"] as? String ?? ""
      RecordingWindow.show(
        id: id, title: args["title"] as? String ?? "Recording", bytes: args["bytes"] as? Int ?? 0, part: args["part"] as? Int ?? 1,
        fetch: { [weak self] number, got in
          guard let self else { return got(nil) }
          self.channel.invokeMethod("part", arguments: ["id": id, "number": number]) { got($0 as? String) }
        },
        closed: { [weak self] in self?.channel.invokeMethod("closed", arguments: ["id": id]) })
      result(nil)

    case "close":
      RecordingWindow.close(id: args["id"] as? String ?? "")
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func letGo() {
    tracks?.letGo()
    tracks = nil
    recorder = nil
  }
}
