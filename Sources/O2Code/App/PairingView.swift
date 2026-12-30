import SwiftUI

struct PairingView: View {
  @Environment(AppModel.self) private var model
  @State private var link = ""
  @State private var error: String?
  @State private var isPairing = false

  var body: some View {
    VStack(spacing: 20) {
      Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 52, weight: .light)).foregroundStyle(.tint)
      VStack(spacing: 6) {
        Text("Connect to T3 Code").font(.largeTitle.weight(.semibold))
        Text("In T3 Code, open Settings, choose Sharing & access, and create a link. Or run t3 pair in a terminal.")
          .foregroundStyle(.secondary).multilineTextAlignment(.center)
      }
      HStack {
        TextField("Pairing link", text: $link, prompt: Text("http://127.0.0.1:3773/pair#token=…"))
          .textFieldStyle(.roundedBorder).labelsHidden().onSubmit(pair)
        Button("Connect", action: pair).buttonStyle(.borderedProminent).disabled(link.isEmpty || isPairing)
      }
      .controlSize(.large)
      Text(error ?? " ").font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
    }
    .frame(maxWidth: 460)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(40)
  }

  private func pair() {
    guard !isPairing, !link.isEmpty else { return }
    isPairing = true
    error = nil
    Task {
      do { try await model.pair(link: link) } catch { self.error = error.localizedDescription }
      isPairing = false
    }
  }
}
