import O2Core
import SwiftUI

/// Above the message box while an answer is read: the sentence, the speed, pause and stop.
struct ReaderBar: View {
  private var reader: Reader { .shared }

  var body: some View {
    if reader.id != nil {
      HStack(spacing: 10) {
        Button(reader.isPaused ? "Resume Reading" : "Pause Reading", systemImage: reader.isPaused ? "play.fill" : "pause.fill") {
          if reader.isPaused { reader.resume() } else { reader.pause() }
        }
        .labelStyle(.iconOnly).help(reader.isPaused ? "Resume reading" : "Pause reading").frame(width: 18)
        Text(reader.isPaused ? "Paused" : "Reading aloud").fontWeight(.medium).fixedSize()
        Text(reader.sentence).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
        SpeedPicker().labelsHidden().pickerStyle(.menu).fixedSize().help("Speed")
        Button("Stop Reading", systemImage: "stop.fill") { reader.stop() }
          .labelStyle(.iconOnly).help("Stop reading")
      }
      .buttonStyle(.borderless)
      .padding(.horizontal, 16).padding(.vertical, 8).glassEffect(.regular, in: .rect(cornerRadius: 20))
      .accessibilityElement(children: .contain).accessibilityLabel("Read Aloud")
    }
  }
}

/// T3's four speeds.
struct SpeedPicker: View {
  var body: some View {
    Picker("Speed", selection: Binding(get: { VoicePrefs.shared.settings.speed }, set: { Reader.shared.setSpeed($0) })) {
      ForEach(VoiceSettings.speeds, id: \.self) { Text("\($0.formatted())×").tag($0) }
    }
  }
}
