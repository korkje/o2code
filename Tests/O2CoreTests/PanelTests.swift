import Foundation
@testable import O2Core
import Testing

@MainActor @Test func tabsOfThreadsComeBack() {
  let thread = Destination.thread(Ref(server: "mac", id: "one"))
  let plain = Destination.thread(Ref(server: "mac", id: "two"))
  let tabs = PanelSet(open: [.branchChanges, Panel(.file, "a/b.swift", title: "b.swift")], selectedId: "file a/b.swift")
  let back = PanelSet.read(PanelSet.data([thread: tabs, plain: PanelSet(), .settings: tabs]))
  #expect(back == [thread: tabs])
  #expect(PanelSet.read(Data("nonsense".utf8)).isEmpty)
}
