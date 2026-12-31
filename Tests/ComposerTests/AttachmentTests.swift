import O2Core
import T3Kit
import Testing

@testable import Composer

@MainActor @Test func contextPicturesAreSentAsAttachments() {
  let picture = DraftContext(kind: "image", label: "Page", fields: ["attachmentId": "a1", "name": "page.png", "mimeType": "image/png", "sizeBytes": 12, "extra": "x"])
  let others = [DraftContext(kind: "terminal", label: "Terminal", fields: ["attachmentId": "a2"]), DraftContext(kind: "file", label: "Not uploaded")]
  #expect(Draft.attachments(of: [picture] + others) == [["id": "a1", "type": "image", "name": "page.png", "mimeType": "image/png", "sizeBytes": 12]])
}
