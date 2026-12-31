import O2Core
import SwiftUI

/// What stands where the page would be when it can't be shown, with a way on.
struct FailureView: View {
  let tab: Tab
  let failure: PageFailure
  @Environment(AppModel.self) private var model

  var body: some View {
    let host = WebURL(failure.url)?.host ?? failure.url
    ScrollView {
      ContentUnavailableView {
        Label(title, systemImage: symbol)
      } description: {
        switch failure.kind {
        case .unreachable(let message):
          Text("\(host): \(message).")
          Text("Try checking your connection, confirming the dev server is running, and checking the proxy and the firewall.")
        case .certificate(let certificate, let reason):
          Text("\(host): \(reason)")
          Text("Issued to \(certificate.name), by \(certificate.issuer).")
          Text("Fingerprint \(certificate.fingerprint)").font(.caption.monospaced()).textSelection(.enabled)
          Text("Trust it only if you know this certificate belongs to the site.")
        case .crashed:
          Text("The process showing \(host) ended unexpectedly.")
        case .notCarried(let reason, let direct):
          Text("\(host) is on \(tab.server?.name ?? "another machine"), not on this Mac. \(reason)")
          if let direct { Text("Its own address, \(WebURL(direct)?.host ?? direct), works if the server listens on the network.") }
        }
      } actions: {
        switch failure.kind {
        case .certificate:
          Button("Open in Default Browser") { Actions.openExternally(tab) }
          Button("Trust and Remember") { tab.trustCertificate() }
        case .notCarried(_, let direct):
          Button("Try Again") { tab.reload() }.buttonStyle(.glassProminent)
          if let direct { Button("Open \(WebURL(direct)?.host ?? direct)") { tab.open(direct) } }
        default:
          Button("Reload") { tab.reload() }.buttonStyle(.glassProminent)
        }
      }
      .containerRelativeFrame(.vertical)
    }
    .background(.background)
  }

  private var title: String {
    switch failure.kind {
    case .unreachable: "This Site Can’t Be Reached"
    case .certificate: "This Certificate Isn’t Trusted"
    case .crashed: "This Page Stopped Working"
    case .notCarried: "On Another Machine"
    }
  }

  private var symbol: String {
    switch failure.kind {
    case .unreachable: "wifi.exclamationmark"
    case .certificate: "lock.trianglebadge.exclamationmark"
    case .crashed: "exclamationmark.triangle"
    case .notCarried: "network.slash"
    }
  }
}

/// What a page asks, over the page it covers until answered.
struct PromptCard: View {
  let tab: Tab
  let prompt: Prompt
  @State private var first = ""
  @State private var second = ""
  @FocusState private var isFocused: Bool

  var body: some View {
    ZStack {
      Color.black.opacity(0.25).contentShape(.rect).onTapGesture {}.accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 12) {
        Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
        if let message {
          ScrollView { Text(message).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
            .frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
        }
        switch prompt.kind {
        case .question:
          TextField("Answer", text: $first).labelsHidden().focused($isFocused).onSubmit { answer(true) }
        case .signIn:
          TextField("Name", text: $first).textContentType(.username).focused($isFocused)
          SecureField("Password", text: $second).textContentType(.password).onSubmit { answer(true) }
        default: EmptyView()
        }
        HStack {
          Spacer()
          if let cancel { Button(cancel) { answer(false) } }
          Button(accept) { answer(true) }.buttonStyle(.glassProminent)
        }
      }
      .textFieldStyle(.roundedBorder)
      .padding(16)
      .frame(maxWidth: 340)
      // The shadow is the card's alone, or every control in it casts one.
      .background(.background.shadow(.drop(color: .black.opacity(0.3), radius: 18, y: 6)), in: .rect(cornerRadius: 14))
      .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
      .padding(12)
      .accessibilityAddTraits(.isModal)
      .onExitCommand { answer(false) }
    }
    .onAppear {
      if case .question(_, let initial) = prompt.kind { first = initial }
      isFocused = true
    }
  }

  private func answer(_ accepted: Bool) { tab.answer(prompt, accepted, first, second) }

  private var title: String {
    switch prompt.kind {
    case .alert, .confirm, .question: "\(prompt.host) says"
    case .signIn: "Sign in to \(prompt.host)"
    case .permission(let what): "\(prompt.host) wants to \(what)"
    case .openApp(let url): "Open this \(url.scheme ?? "") link?"
    }
  }

  private var message: String? {
    switch prompt.kind {
    case .alert(let message), .confirm(let message), .question(let message, _): String(message.prefix(4000))
    case .signIn(let isRetry): isRetry ? "That name or password wasn’t accepted." : nil
    case .permission: nil
    case .openApp(let url): "A page in the browser wants to open another application:\n\(String(url.absoluteString.prefix(300)))"
    }
  }

  private var accept: String {
    switch prompt.kind {
    case .alert, .confirm, .question: "OK"
    case .signIn: "Sign In"
    case .permission: "Allow"
    case .openApp: "Open"
    }
  }

  private var cancel: String? {
    switch prompt.kind {
    case .alert: nil
    case .permission: "Don’t Allow"
    default: "Cancel"
    }
  }
}
