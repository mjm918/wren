import AVKit
import Cocoa

/// A window of its own that plays a recording, so the rest of Wren can be
/// used while watching. It has the Mac's own player controls.
final class RecordingWindow: NSObject, NSWindowDelegate {
  private static var open: [String: RecordingWindow] = [:]

  private let id: String
  private let window: NSWindow
  private let stream: RecordingStream
  private let player: AVPlayer
  private let closed: () -> Void

  /// Opens the window, or brings it to the front when it is already open.
  static func show(id: String, title: String, bytes: Int, part: Int, fetch: @escaping (Int, @escaping (String?) -> Void) -> Void, closed: @escaping () -> Void) {
    if let there = open[id] {
      there.window.makeKeyAndOrderFront(nil)
      return
    }
    open[id] = RecordingWindow(id: id, title: title, stream: RecordingStream(bytes: bytes, part: part, fetch: fetch), closed: closed)
  }

  static func close(id: String) { open[id]?.window.close() }

  private init(id: String, title: String, stream: RecordingStream, closed: @escaping () -> Void) {
    self.id = id
    self.stream = stream
    self.closed = closed
    player = AVPlayer(playerItem: AVPlayerItem(asset: stream.asset))
    window = PlayerWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 630), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    super.init()
    let view = AVPlayerView()
    view.player = player
    view.controlsStyle = .floating
    view.showsFullScreenToggleButton = true
    window.contentView = view
    window.title = title
    window.isReleasedWhenClosed = false
    window.contentAspectRatio = NSSize(width: 16, height: 9)
    window.contentMinSize = NSSize(width: 480, height: 270)
    window.collectionBehavior = [.fullScreenPrimary]
    window.center()
    window.setFrameAutosaveName("WrenRecordingWindow")
    window.delegate = self
    window.makeKeyAndOrderFront(nil)
    player.play()
  }

  func windowWillClose(_: Notification) {
    player.pause()
    player.replaceCurrentItem(with: nil)
    stream.close()
    Self.open[id] = nil
    closed()
  }
}

/// Closes with Command-W like every Mac window.
private final class PlayerWindow: NSWindow {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
      performClose(nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}
