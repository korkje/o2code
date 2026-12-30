import SwiftUI

/// Parts of T3 Code that have a place here but no implementation yet.
enum Feature: String, CaseIterable, Identifiable {
  case settings, pullRequests, usage, terminal, browser, files, commit, scripts

  var id: String { rawValue }

  var title: String {
    switch self {
    case .settings: "Settings"
    case .pullRequests: "Pull Requests"
    case .usage: "Usage"
    case .terminal: "Terminal"
    case .browser: "Browser"
    case .files: "Files"
    case .commit: "Commit, Push & Pull Request"
    case .scripts: "Project Scripts"
    }
  }

  var symbol: String {
    switch self {
    case .settings: "gearshape"
    case .pullRequests: "arrow.triangle.pull"
    case .usage: "chart.bar"
    case .terminal: "terminal"
    case .browser: "globe"
    case .files: "folder"
    case .commit: "arrow.up.circle"
    case .scripts: "play.rectangle"
    }
  }
}

/// Stands where a feature will be, and leads to the app that has it today.
struct NotBuiltYet: View {
  let feature: Feature

  var body: some View {
    ContentUnavailableView {
      Label(feature.title, systemImage: feature.symbol)
    } description: {
      Text("Not in o2code yet. Your threads are in T3 Code too.")
    } actions: {
      Button("Open T3 Code", action: openT3)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func openT3() {
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.t3tools.t3code") else { return NSSound.beep() }
    NSWorkspace.shared.openApplication(at: app, configuration: .init())
  }
}
