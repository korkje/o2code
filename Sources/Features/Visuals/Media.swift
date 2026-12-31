import AVKit
import O2Core
import SwiftUI
import T3Kit

/// Film and sound that a message links to, played here with AVKit.
enum Media {
  /// The extensions T3 takes for film and sound (video.ts and mediaPreview.ts) that AVKit plays.
  nonisolated static let video: Set = ["mp4", "m4v", "mov"]
  nonisolated static let audio: Set = ["mp3", "wav", "m4a", "aac", "aiff", "flac"]

  /// The file a link names, when it is film or sound that can be played. Web links stay links:
  /// loading one would tell its owner that the message was read.
  nonisolated static func path(_ link: URL) -> String? {
    var text = link.isFileURL ? link.path(percentEncoded: false) : link.relativeString
    if !link.isFileURL {
      // `demo.mp4:1` reads as a scheme, so only real schemes are turned away.
      if let scheme = text.prefixMatch(of: /([A-Za-z][A-Za-z0-9+\-]*):/), scheme.output.1.firstMatch(of: /\./) == nil { return nil }
      text = String(text.prefix { $0 != "#" && $0 != "?" })
      text = text.removingPercentEncoding ?? text
    }
    text = text.replacing(/:\d+(:\d+)?$/, with: "")
    let kind = (text as NSString).pathExtension.lowercased()
    return video.contains(kind) || audio.contains(kind) ? text : nil
  }

  /// Takes such links before the file viewer does, which can't play them.
  static func handle(_ link: URL, _ model: AppModel) -> Bool {
    guard let path = path(link), let thread = model.openThread else { return false }
    let resource: JSON = ["_tag": "media-file", "threadId": .string(thread.id.id), "path": .string(path)]
    play(resource, name: (path as NSString).lastPathComponent, isSound: audio.contains((path as NSString).pathExtension.lowercased()), thread, model)
    return true
  }

  static func play(_ file: Entry.Attachment, _ model: AppModel) {
    guard let thread = model.openThread else { return }
    play(["_tag": "attachment", "attachmentId": .string(file.id)], name: file.name, isSound: file.mimeType.hasPrefix("audio/"), thread, model)
  }

  private static func play(_ resource: JSON, name: String, isSound: Bool, _ thread: ThreadModel, _ model: AppModel) {
    Task {
      do {
        Visuals.app = model
        let url = try await Visuals.asset(resource, for: thread).url
        play(url, name: name, isSound: isSound)
      } catch {
        model.problem = "Couldn’t play \(name). \(error.localizedDescription)"
      }
    }
  }

  private(set) static var player: AVPlayer?

  static func play(_ url: URL, name: String, isSound: Bool) {
    let player = AVPlayer(url: url)
    self.player = player
    let viewer = Viewer.show(name, PlayerView(player: player, isSound: isSound)) {
      player.pause()
      if self.player === player { self.player = nil }
    }
    if isSound { viewer.window.setContentSize(NSSize(width: 520, height: 64)) }
    // A test run makes no sound.
    if !AppModel.isStudio { player.play() }
  }
}

private struct PlayerView: NSViewRepresentable {
  let player: AVPlayer
  /// Sound has nothing to lay floating controls over.
  let isSound: Bool

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = isSound ? .inline : .floating
    view.allowsPictureInPicturePlayback = true
    view.player = player
    return view
  }

  func updateNSView(_ view: AVPlayerView, context: Context) {}
}
