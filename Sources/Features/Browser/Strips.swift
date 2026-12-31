import AppKit
import O2Core
import SwiftUI

/// Says that the page comes from another machine, and under which port numbers.
struct CarriedNote: View {
  let tab: Tab
  let server: Server

  var body: some View {
    let carried = Forwards.shared.carried(server.id)
    if !carried.isEmpty, tab.url.flatMap(WebURL.init).map({ Hosts.isThisMachine($0.hostname) }) == true {
      let moved = carried.filter { $0.there != $0.here }
      Label {
        Text(
          "From \(server.name), through o2code."
            + (moved.isEmpty ? "" : " " + moved.map { "Port \($0.there) is \($0.here) on this Mac." }.joined(separator: " ")))
      } icon: {
        Image(systemName: "network")
      }
      .font(.callout).foregroundStyle(.secondary)
      .help("Ports carried to this Mac: \(carried.map { String($0.there) }.joined(separator: ", ")). Other ports of that machine are not reachable from the page.")
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 10).padding(.vertical, 5)
      Divider()
    }
  }
}

struct FindBar: View {
  let tab: Tab

  var body: some View {
    @Bindable var tab = tab
    HStack(spacing: 4) {
      Field(
        text: $tab.query, prompt: "Find in page", focus: BrowserStore.shared.findRequests,
        onSubmit: { flags in Task { await tab.find(backwards: flags.contains(.shift)) } }, onCancel: close)
      if let matches = tab.matches, !tab.query.isEmpty {
        Text(matches.count == 0 ? "Not found" : "\(matches.index)/\(matches.count)")
          .font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
      }
      Button("Previous Match", systemImage: "chevron.up") { Task { await tab.find(backwards: true) } }.disabled(tab.query.isEmpty)
      Button("Next Match", systemImage: "chevron.down") { Task { await tab.find() } }.disabled(tab.query.isEmpty)
      Button("Done", systemImage: "xmark", action: close)
    }
    .labelStyle(.iconOnly).buttonStyle(.borderless)
    .padding(.horizontal, 8).padding(.vertical, 5)
    .task(id: tab.query) {
      try? await Task.sleep(for: .milliseconds(120))
      if !Task.isCancelled, tab.query != tab.searched || tab.query.isEmpty { await tab.find() }
    }
    .onAppear { BrowserStore.shared.findRequests += 1 }
    Divider()
  }

  private func close() {
    tab.endFinding()
    tab.view?.window?.makeFirstResponder(tab.view)
  }
}

/// The page's size when it has one of its own.
struct DeviceBar: View {
  let tab: Tab
  @State private var width = 0
  @State private var height = 0

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { devices; size; buttons }
      VStack(spacing: 4) {
        devices
        HStack(spacing: 8) { size; buttons }
      }
    }
    .controlSize(.small)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 8).padding(.vertical, 5)
    .onChange(of: tab.viewport, initial: true) { _, viewport in
      width = viewport?.width ?? 0
      height = viewport?.height ?? 0
    }
    Divider()
  }

  private var devices: some View {
    Picker("Device", selection: Binding { tab.viewport?.device ?? "" } set: { id in
      if let device = Viewport.devices.first(where: { $0.id == id }) {
        tab.viewport = device.viewport
      } else if let viewport = tab.viewport {
        tab.viewport = Viewport(width: viewport.width, height: viewport.height)
      }
    }) {
      Text("Free Size").tag("")
      Divider()
      ForEach(Viewport.devices.filter { !$0.isTablet }) { Text($0.name).tag($0.id) }
      Divider()
      ForEach(Viewport.devices.filter(\.isTablet)) { Text($0.name).tag($0.id) }
    }
    .labelsHidden().fixedSize()
  }

  private var size: some View {
    HStack(spacing: 4) {
      side("Width", $width)
      Text("×").foregroundStyle(.secondary).accessibilityHidden(true)
      side("Height", $height)
    }
  }

  private func side(_ name: String, _ value: Binding<Int>) -> some View {
    TextField(name, value: value, format: .number.grouping(.never))
      .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.center).monospacedDigit()
      .frame(width: 52)
      .onSubmit {
        let new = Viewport(width: width, height: height)
        if new.width != tab.viewport?.width || new.height != tab.viewport?.height { tab.viewport = new }
        width = new.width
        height = new.height
      }
  }

  private var buttons: some View {
    HStack(spacing: 4) {
      Button("Rotate", systemImage: "rectangle.portrait.rotate") { tab.viewport = tab.viewport?.rotated }
      Button("Fill the Panel", systemImage: "xmark") { tab.viewport = nil }
    }
    .labelStyle(.iconOnly).buttonStyle(.borderless)
  }
}

struct NoticeRow: View {
  let text: String
  let dismiss: () -> Void

  var body: some View {
    Divider()
    HStack(alignment: .firstTextBaseline) {
      Label(text, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      Button("Dismiss", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly).buttonStyle(.borderless)
    }
    .padding(.horizontal, 10).padding(.vertical, 6)
  }
}

struct DownloadRow: View {
  let tab: Tab
  let download: PageDownload

  var body: some View {
    Divider()
    HStack(spacing: 8) {
      switch download.state {
      case .running: ProgressView().controlSize(.small)
      case .done: Image(systemName: "arrow.down.circle")
      case .failed: Image(systemName: "exclamationmark.triangle")
      }
      VStack(alignment: .leading, spacing: 1) {
        Text(download.name).lineLimit(1).truncationMode(.middle)
        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      }
      Spacer(minLength: 8)
      if download.state == .done, let file = download.file {
        Button("Show in Finder") { if !AppModel.isStudio { NSWorkspace.shared.activateFileViewerSelecting([file]) } }.controlSize(.small)
      }
      Button("Dismiss", systemImage: "xmark") { tab.dismiss(download) }.labelStyle(.iconOnly).buttonStyle(.borderless)
    }
    .padding(.horizontal, 10).padding(.vertical, 6)
  }

  private var detail: String {
    switch download.state {
    case .running: "Downloading from \(download.host)"
    case .done: "Saved to Downloads, from \(download.host)."
    case .failed(let reason): "The download failed. \(reason)"
    }
  }
}

/// The bar while marking a page: how to mark, the note, and what to do with it.
struct PickBar: View {
  let tab: Tab
  let picker: Marking
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var picker = picker
    Divider()
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Picker("Mark", selection: $picker.tool) {
          ForEach(Marking.Tool.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        Spacer(minLength: 8)
        Text(picker.summary).font(.callout).foregroundStyle(.secondary).lineLimit(1)
      }
      Field(
        text: $picker.comment, prompt: "Describe the change…", focus: picker.noteRequests,
        onSubmit: { _ in Task { await picker.attach(to: model) } }, onCancel: { tab.endMarking() })
      HStack {
        Text(picker.failure ?? "Click to mark, Shift for more. Drag for a region.")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 8)
        if picker.isAttaching { ProgressView().controlSize(.small) }
        Button("Cancel") { tab.endMarking() }
        Button("Attach") { Task { await picker.attach(to: model) } }.buttonStyle(.glassProminent).disabled(picker.isAttaching)
      }
    }
    .padding(10)
  }
}
