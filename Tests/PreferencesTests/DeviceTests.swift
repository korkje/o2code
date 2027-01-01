import T3Kit
import Testing
@testable import Preferences

@Suite struct DeviceTests {
  @Test func takesWhatT3Has() {
    let t3: [String: JSON] = ["diffLayout": "split", "wordWrap": false, "followUpBehavior": "queue"]
    let out = Device.defaults(from: { t3[$0] })
    #expect(out["diffSplit"] as? Bool == true)
    #expect(out["diffWrap"] as? Bool == false)
    #expect(out["fileWrap"] as? Bool == false)
    #expect(out["followUpBehavior"] as? String == "queue")
    #expect(out["diffFilesCollapsed"] == nil)
    #expect(Device.defaults(from: { _ in "sideways" })["followUpBehavior"] == nil)
  }

  @Test func listsOnlyWhatDiffersFromTheDefault() {
    let values: [String: JSON] = ["diffSplit": true, "sendShortcut": "enter"]
    #expect(DeviceSetting.changed { values[$0.name] }.map(\.name) == ["diffSplit"])
  }

  @Test func addsABindingBesideTheOthers() throws {
    let draft = KeyDraft.adding("script.test.run")
    #expect(draft.isNew)
    let call = KeyDraft.upsert(draft.row.command, chord: try #require(Chord(parsing: "mod+y")), when: "", replacing: draft.row)
    #expect(call.1["replace"] == nil)
    #expect(call.1["command"]?.string == "script.test.run")
  }
}
