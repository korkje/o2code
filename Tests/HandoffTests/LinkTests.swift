import Foundation
import Testing

@testable import Handoff
import T3Kit

private func json(_ text: String) -> JSON {
  try! JSON.parse(text)
}

private let now = Date(timeIntervalSince1970: 1_767_225_600)  // 2026-01-01
private let day: TimeInterval = 86_400

private func link(status: String = "reachable", expiresIn days: Double = 30, lastError: String? = nil) -> PeerLink {
  var link = PeerLink(json(#"{"environmentId":"e","label":"Homelab","access":"auto","status":"\#(status)"}"#))!
  link.expiresAt = now.addingTimeInterval(days * day)
  link.lastError = lastError
  return link
}

@Suite struct PeerLinks {
  @Test func readsTheSummary() {
    let link = PeerLink(
      json(
        #"{"environmentId":"e1","label":"Homelab","urls":["https://homelab.example"],"access":"read-only","linkedAt":"2026-01-01T00:00:00.000Z","expiresAt":"2026-01-31T00:00:00.000Z","lastReachedAt":null,"lastError":null,"status":"reachable"}"#
      ))
    #expect(link?.label == "Homelab")
    #expect(link?.urls == ["https://homelab.example"])
    #expect(link?.access.name == "Read Only")
    #expect(link?.expiresAt == JSON.parseDate("2026-01-31T00:00:00.000Z"))
    #expect(PeerLink(json(#"{"label":"No identity"}"#)) == nil)
  }

  @Test func healthAsT3WorksItOut() {
    #expect(link().health(now: now) == .reachable(expiresInDays: nil))
    #expect(link(expiresIn: 5).health(now: now) == .reachable(expiresInDays: 5))
    #expect(link(expiresIn: 0.5).health(now: now) == .reachable(expiresInDays: 1))
    #expect(link(expiresIn: 5.1).health(now: now) == .reachable(expiresInDays: nil))
    #expect(link(status: "expired").health(now: now) == .expired)
    #expect(link(expiresIn: 0).health(now: now) == .expired)
    #expect(link(status: "unreachable").health(now: now) == .unreachable(nil))
    #expect(link(status: "unreachable", lastError: "No route.").health(now: now) == .unreachable("No route."))
    // It answers, but the last call over the link failed.
    #expect(link(lastError: "The session was revoked.").health(now: now) == .failing("The session was revoked."))
  }

  @Test func saysTheHealthInASentence() {
    #expect(PeerLink.Health.expired.text == "Expired. Link it again with a new pairing code.")
    #expect(PeerLink.Health.unreachable(nil).text == "Not answering right now.")
    #expect(PeerLink.Health.reachable(expiresInDays: nil).text == "Reachable")
    #expect(PeerLink.Health.reachable(expiresInDays: 1).text == "Expires in 1 day. Link it again to renew.")
    #expect(PeerLink.Health.reachable(expiresInDays: 3).text == "Expires in 3 days. Link it again to renew.")
  }

  @Test func offersT3sLevels() {
    #expect(LinkAccess.choices.map(\.value) == ["read-only", "approval-required", "auto-accept-edits", "auto", "full-access"])
    #expect(LinkAccess("full-access").name == "Full Access")
    // A level from a newer server is shown as it is.
    #expect(LinkAccess("admin").name == "admin")
    #expect(LinkAccess("admin").detail.isEmpty)
  }

  @Test func onlyAPolicyThatSaysNoTurnsLinksOff() {
    #expect(
      LinkPolicy.denial(json(#"{"organization":"Example Co","limits":{"linkedEnvironments":false}}"#))
        == "Example Co's policy does not allow linked environments.")
    #expect(LinkPolicy.denial(json(#"{"organization":"Example Co","limits":{"linkedEnvironments":true}}"#)) == nil)
    #expect(LinkPolicy.denial(json(#"{"organization":"Example Co","limits":{}}"#)) == nil)
    #expect(LinkPolicy.denial(json(#"{"organization":"Example Co"}"#)) == nil)
    #expect(LinkPolicy.denial(nil) == nil)
  }
}
