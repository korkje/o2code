import AppKit
import O2Core
import SwiftUI

/// The microphone in the message box. While it listens it holds the level, the time and Stop.
struct MicButton: View {
  @Environment(AppModel.self) private var model
  /// Progress of a download can be put away while it goes on.
  @State private var hidesProgress = false

  private var dictation: Dictation { .shared }

  var body: some View {
    if dictation.prefs.settings.dictation {
      content
        .popover(isPresented: popover, arrowEdge: .top) { MicPopover() }
        .onChange(of: dictation.phase) { old, new in announce(old, new) }
    }
  }

  @ViewBuilder private var content: some View {
    switch dictation.phase {
    case .idle:
      Button("Dictate", systemImage: "mic") { dictation.start(model) }
        .labelStyle(.iconOnly).help(help("Dictate"))
    case .preparing:
      Button { dictation.cancel() } label: { ProgressView().controlSize(.small).frame(width: 16, height: 16) }
        .help("Cancel dictation (Esc)").accessibilityLabel("Cancel Dictation")
    case .downloading(let fraction):
      Button { hidesProgress = false } label: {
        ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.small).frame(width: 16, height: 16)
      }
      .help("Downloading the speech model").accessibilityLabel("Downloading the Speech Model")
    case .listening:
      HStack(spacing: 0) {
        Button("Discard Dictation", systemImage: "xmark") { dictation.cancel() }
          .labelStyle(.iconOnly).help("Discard what was dictated (Esc)")
        Meter(level: dictation.level, since: dictation.since)
        Button { dictation.stop() } label: { Image(systemName: "stop.circle.fill").font(.title3).foregroundStyle(.red) }
          .help(help("Stop")).accessibilityLabel("Stop Dictating")
      }
    case .finishing:
      ProgressView().controlSize(.small).frame(width: 32, height: 28).accessibilityLabel("Finishing the Transcript")
    case .cleaning:
      HStack(spacing: 4) {
        ProgressView().controlSize(.small).accessibilityLabel("Cleaning Up the Transcript")
        Button("Skip Cleanup") { dictation.skipCleanup() }.help("Keep the transcript as it is").fixedSize()
      }
    }
  }

  private var popover: Binding<Bool> {
    Binding {
      if case .downloading = dictation.phase { return !hidesProgress }
      return dictation.trouble != nil
    } set: { shows in
      guard !shows else { return }
      if case .downloading = dictation.phase { hidesProgress = true } else { dictation.trouble = nil }
    }
  }

  private func help(_ action: String) -> String {
    guard let shortcut = model.shortcuts["composer.dictation"] else { return action }
    let flags: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
    let marks = flags.filter { shortcut.modifiers.contains($0.0) }.map(\.1).joined()
    return "\(action) (\(marks)\(shortcut.key.uppercased()))"
  }

  private func announce(_ old: Dictation.Phase, _ new: Dictation.Phase) {
    if new == .listening { AccessibilityNotification.Announcement("Listening").post() }
    if old == .listening { AccessibilityNotification.Announcement("Stopped listening").post() }
  }
}

/// How loud it is and for how long it has listened.
private struct Meter: View {
  let level: Double
  let since: Date

  private static let shape = [0.45, 0.75, 1, 0.75, 0.45]

  var body: some View {
    HStack(spacing: 6) {
      HStack(spacing: 2) {
        ForEach(Self.shape.indices, id: \.self) { index in
          Capsule().frame(width: 2.5, height: 3 + 13 * level * Self.shape[index])
        }
      }
      .frame(height: 16).animation(.linear(duration: 0.12), value: level).accessibilityHidden(true)
      TimelineView(.periodic(from: since, by: 1)) { context in
        Text(Duration.seconds(max(0, context.date.timeIntervalSince(since))).formatted(.time(pattern: .minuteSecond)))
          .font(.callout).monospacedDigit().fixedSize()
          .accessibilityLabel("Listening")
      }
    }
    .foregroundStyle(.secondary).padding(.horizontal, 4)
  }
}

/// What stands in the way, and the way past it.
private struct MicPopover: View {
  @Environment(AppModel.self) private var model
  private var dictation: Dictation { .shared }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if case .downloading(let fraction) = dictation.phase {
        Text("Downloading the Speech Model").font(.headline)
        ProgressView(value: fraction).accessibilityLabel("Download Progress")
        HStack {
          Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().foregroundStyle(.secondary)
          Spacer()
          Button("Cancel") { dictation.cancel() }
        }
      } else if let trouble = dictation.trouble {
        Text(trouble.title).font(.headline)
        Text(trouble.message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
          Spacer()
          action(trouble)
        }
      }
    }
    .buttonStyle(.automatic).padding(14).frame(width: 280)
  }

  @ViewBuilder private func action(_ trouble: Trouble) -> some View {
    switch trouble {
    case .refused:
      Button("Open System Settings") { dictation.mac.openMicrophoneSettings() }.keyboardShortcut(.defaultAction)
    case .needsModel(let language):
      Button("Download") { dictation.download(language) }.keyboardShortcut(.defaultAction)
    case .ready:
      Button("Start Dictating") { dictation.start(model) }.keyboardShortcut(.defaultAction)
    case .unsupported, .noSpeech:
      Button("Voice Settings") {
        dictation.trouble = nil
        model.settingsPane = "voice"
        model.destination = .settings
      }
    case .noMicrophone, .disconnected, .failed:
      Button("Try Again") { dictation.start(model) }
    case .unavailable, .notCleaned:
      Button("OK") { dictation.trouble = nil }.keyboardShortcut(.defaultAction)
    }
  }
}
