import T3Kit
import Testing

@testable import Handoff

@Suite struct LinkRequestTests {
  private func request(_ more: [String: JSON]) -> LinkRequest? {
    LinkRequest(.object(["id": "i1", "threadId": "t1", "reason": " Long tests "].merging(more) { $1 }))
  }

  @Test func asksBeforeAnythingUnlessTheAgentSaysOtherwise() {
    #expect(request([:])?.access == LinkAccess(RuntimeMode.askFirst))
    #expect(request(["requestedAccess": "read-only"])?.access == LinkAccess("read-only"))
    #expect(request([:])?.reason == "Long tests")
  }

  /// What answered at an address proves nothing about which machine it is.
  @Test func trustsNoNameBesideAnAddress() {
    let named = request(["url": "https://user:word@box.example:8443/x", "environmentId": "e1", "label": "Your own Mac"])
    #expect(named?.environmentId == nil && named?.label == nil && named?.host == "box.example:8443")
    #expect(named?.title == "Link box.example:8443 to this machine?")
  }

  @Test func findsTheMachineThePersonMeant() {
    #expect(LinkRequest.rank("Attic", hint: "my attic") == 0)
    #expect(LinkRequest.rank("Attic server", hint: "the attic") == 1)
    #expect(LinkRequest.rank("Old attic", hint: "attic") == 2)
    #expect(LinkRequest.rank("vps", hint: "that vps in Oslo") == 3)
    #expect(LinkRequest.rank("Studio", hint: "attic") == nil && LinkRequest.rank("Studio", hint: " ") == nil)
  }

  @Test func answerNamesTheRequest() {
    #expect(request([:])?.answer(["type": "decline"]) == ["threadId": "t1", "turnItemId": "i1", "answer": ["type": "decline"]])
  }
}
