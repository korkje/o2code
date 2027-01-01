import SwiftUI

/// What is above the settings on every page that has it: the choice of machine, and what went wrong.
/// All pages share it, so nothing moves from one to the next.
package struct SettingsTop<Picker: View>: View {
  let failure: String?
  let dismiss: () -> Void
  let picker: Picker?

  package init(failure: String?, dismiss: @escaping () -> Void, @ViewBuilder picker: () -> Picker?) {
    (self.failure, self.dismiss, self.picker) = (failure, dismiss, picker())
  }

  package var body: some View {
    if let picker { picker.fixedSize().frame(maxWidth: .infinity, alignment: .trailing).padding(.horizontal, 20).padding(.top, 12) }
    if let failure {
      HStack(alignment: .firstTextBaseline) {
        // No fixed size: the window takes its least height from the panes, and fixed text would wrap to it at no width.
        Label(failure, systemImage: "exclamationmark.triangle").textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        Button("Dismiss", action: dismiss)
      }
      .padding(.horizontal, 20).padding(.top, 10)
    }
  }
}
