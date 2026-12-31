import O2Core
import SwiftUI

/// What is left of each provider's limits, pooled over the accounts that use it.
struct LimitsView: View {
  let servers: [Server]
  private let store = UsageStore.shared

  var body: some View {
    let environments = store.limitEnvironments(servers)
    let accounts = LimitRules.accounts(environments)
    let quotas = LimitRules.quotaSources(environments)
    let links = LimitRules.externalLinks(environments)
    let notices = LimitRules.notices(environments)
    let online = servers.filter { $0.status == .online }
    @Bindable var store = store
    VStack(alignment: .leading, spacing: 28) {
      if store.redeeming { ProgressView("Using the reset credit…").controlSize(.small) }
      if let result = store.resetResult {
        Label(result, systemImage: "arrow.counterclockwise").fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
      TimelineView(.periodic(from: .now, by: 30)) { time in
        VStack(alignment: .leading, spacing: 28) {
          ForEach(LimitRules.pools(accounts, now: time.date)) { pool in
            PoolView(pool: pool, links: links.filter { $0.driver == pool.driver }, now: time.date, servers: servers)
          }
          ForEach(quotas, id: \.key) { quota in
            QuotaView(source: quota.source, label: quota.label, now: time.date)
          }
        }
      }
      let pooled = Set(accounts.map(\.driver))
      ForEach(links.filter { !pooled.contains($0.driver) }) { UsageLink(link: $0) }
      if accounts.isEmpty, quotas.isEmpty, links.isEmpty {
        if online.contains(where: { store.facts[$0.id]?.loaded != true }) {
          ProgressView("Reading limits…").frame(maxWidth: .infinity).padding(.top, 60)
        } else if !online.isEmpty {
          ContentUnavailableView(
            "No Limits", systemImage: "gauge.with.dots.needle.33percent",
            description: Text("No provider on the selected machines reports subscription limits.")
          )
          .frame(maxWidth: .infinity).padding(.top, 40)
        }
      }
      if !notices.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Text("Notices").font(.headline).accessibilityAddTraits(.isHeader)
          ForEach(notices, id: \.self) { notice in
            Label(notice, systemImage: "exclamationmark.circle").foregroundStyle(.secondary).textSelection(.enabled)
          }
        }
        .id("notices")
      }
    }
    // The question is the page's, so it outlives the popover that asked it.
    .confirmationDialog(
      "Use a reset credit?", isPresented: Binding(get: { store.pendingReset != nil }, set: { if !$0 { store.pendingReset = nil } }),
      presenting: store.pendingReset
    ) { pending in
      Button("Use Credit") {
        guard let server = servers.first(where: { $0.id == pending.serverId }) else { return }
        Task { await store.redeem(pending.choice.target, on: server) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { pending in
      Text(pending.choice.confirmation)
    }
    // A studio run cannot click, so it asks for the question to look at. It never answers it.
    .onChange(of: store.anchor) {
      guard AppModel.isStudio, store.anchor == "confirm-reset", let server = servers.first,
        let account = accounts.first(where: { $0.redeem != nil && $0.limits.resetCredits != nil }),
        let credits = account.limits.resetCredits, let redeem = account.redeem,
        let choice = LimitRules.resetChoices(credits, redeem.target, now: .now).first
      else { return }
      store.pendingReset = .init(choice: choice, serverId: server.id)
    }
  }
}

private struct UsageLink: View {
  let link: ExternalLink

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(LimitRules.name(of: link.driver)).font(.headline)
      if let message = link.message { Text(message).foregroundStyle(.secondary) }
      Text(link.accounts.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
      if let url = URL(string: link.url), url.scheme == "https" || url.scheme == "http" {
        Link(link.label, destination: url)
      }
    }
  }
}

/// One provider's windows, each a bar with a part per account.
private struct PoolView: View {
  let pool: LimitPool
  let links: [ExternalLink]
  let now: Date
  let servers: [Server]

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 8) {
        AgentMark(driver: pool.driver, name: LimitRules.name(of: pool.driver)).frame(width: 18, height: 18)
        Text(LimitRules.name(of: pool.driver)).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Text("\(pool.accounts.count) account\(pool.accounts.count == 1 ? "" : "s")").foregroundStyle(.secondary)
        Spacer()
        ForEach(links) { link in
          if let url = URL(string: link.url), url.scheme == "https" || url.scheme == "http" {
            Link(link.label, destination: url)
          }
        }
      }
      ForEach(LimitRules.shownWindows(pool)) { window in
        WindowView(pool: pool, window: window, now: now, servers: servers)
      }
      if let read = pool.accounts.map(\.limits.checkedAt).min() {
        Text("Read \(read.formatted(.relative(presentation: .named)))")
          .font(.footnote).foregroundStyle(.secondary)
          .help(read.formatted(date: .abbreviated, time: .shortened))
      }
    }
    .id("pool-\(pool.driver)")
  }
}

private struct WindowView: View {
  let pool: LimitPool
  let window: PoolWindow
  let now: Date
  let servers: [Server]
  private let store = UsageStore.shared
  @State private var shown: String?

  var body: some View {
    let title = LimitRules.title(of: window, in: pool)
    let next = window.resets.first { $0.at > now && (window.members.count == 1 || $0.restores > 0) }
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline) {
        Text(title.label).fontWeight(.medium)
        if let pace = window.pace {
          Label(pace.short, systemImage: pace.symbol).font(.callout)
            .foregroundStyle(pace == .ahead ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .help(pace.text)
        }
        Spacer()
        Text("\(window.remaining)% left").font(.title3.weight(.semibold)).monospacedDigit()
      }
      .accessibilityElement(children: .combine)
      if let detail = title.detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
      HStack(spacing: 2) {
        ForEach(window.columns) { column in segment(column, title.label) }
      }
      HStack {
        if let next {
          let restores = window.members.count > 1 ? " +\(next.restores)%" : ""
          Text("Resets\(restores) in \(LimitRules.duration(next.at.timeIntervalSince(now)))")
            .help(next.at.formatted(date: .abbreviated, time: .shortened))
        }
        Spacer()
        if let paceRemaining = window.paceRemaining { Text("Even pace: \(paceRemaining)% left by now") }
      }
      .font(.callout).foregroundStyle(.secondary)
    }
  }

  private func segment(_ column: PoolWindow.Column, _ label: String) -> some View {
    let left = column.member.map { LimitRules.remaining($0.window) }
    let name = column.account.displayName ?? (column.account.email == nil ? column.account.key : "Account \(number(column.account))")
    let hasPace = column.member.flatMap { LimitRules.paceRemaining($0.window, now: now) } != nil
    let help = left.map { "\(name): \($0)% left" + (hasPace ? "\nThe line is where even spending would be." : "") } ?? "\(name): no such limit"
    var value = "No such limit"
    if let member = column.member, let left {
      let resets = LimitRules.resets(member.window, now: now)
      value = resets.map { "\(left)% left, \($0)" } ?? "\(left)% left"
    }
    return Button {
      shown = column.id
    } label: {
      LimitBar(remaining: left, evenPace: column.member.flatMap { LimitRules.paceRemaining($0.window, now: now) }, height: 16).contentShape(.rect)
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel("\(label), \(name)")
    .accessibilityValue(value)
    .accessibilityHint("Shows the account")
    .popover(isPresented: Binding(get: { shown == column.id }, set: { if !$0 { shown = nil } }), arrowEdge: .bottom) {
      AccountView(account: column.account, name: name, member: column.member, window: window, now: now, servers: servers)
    }
    .onChange(of: store.anchor, initial: true) {
      // A studio run cannot click, so it names the account to open.
      if store.anchor == "account-\(pool.driver)", window.id == pool.windows.first?.id, column.id == window.columns.first?.id {
        shown = column.id
      }
    }
  }

  private func number(_ account: LimitAccount) -> Int { (pool.accounts.firstIndex { $0.key == account.key } ?? 0) + 1 }
}

/// A bar that empties as a limit is used.
struct LimitBar: View {
  /// Percent left, or nil for an account without this window.
  let remaining: Int?
  /// Percent that would be left now with even spending. As in T3, a line marks it in a gap in the bar.
  var evenPace: Int?
  var height: CGFloat = 6

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      let mark = width < 6 ? nil : evenPace.map { min(max(width * Double($0) / 100, 3), width - 3) }
      ZStack(alignment: .leading) {
        Rectangle().fill(.primary.opacity(remaining == nil ? 0.04 : 0.1))
        Rectangle().fill(tint).frame(width: width * Double(remaining ?? 0) / 100)
      }
      .clipShape(.rect(cornerRadius: min(5, height / 2)))
      .mask(alignment: .leading) {
        if let mark {
          HStack(spacing: 6) {
            Rectangle().frame(width: mark - 3)
            Rectangle()
          }
        } else {
          Rectangle()
        }
      }
      .overlay(alignment: .leading) {
        if let mark { Capsule().fill(.primary).frame(width: 2, height: height + 4).offset(x: mark - 1) }
      }
    }
    .frame(height: height)
  }

  private var tint: Color {
    guard let remaining else { return .clear }
    return remaining <= 10 ? .red : remaining <= 20 ? .orange : .accentColor
  }
}

/// One account behind a part of the bar, with its reset credits.
struct AccountView: View {
  let account: LimitAccount
  let name: String
  let member: PoolMember?
  let window: PoolWindow
  let now: Date
  let servers: [Server]
  private let store = UsageStore.shared
  @State private var showsEmail = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(name).font(.headline)
      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
        if let email = account.email {
          GridRow {
            label("Email")
            // Hidden until asked for, so a shared screen shows no address.
            if showsEmail { Text(email).textSelection(.enabled) } else { Button("Show") { showsEmail = true }.buttonStyle(.link) }
          }
        }
        if let plan = account.plan { row("Plan", plan) }
        if !account.places.isEmpty {
          row("Signed in", account.places.map(\.label).joined(separator: ", "))
        } else if let source = account.sourceLabel {
          row("Via", source)
        }
        if let member {
          row("Left", "\(LimitRules.remaining(member.window))%")
          row("Used", "\(100 - LimitRules.remaining(member.window))%")
          if let at = member.window.resetsAt, let countdown = LimitRules.resets(member.window, now: now, style: .short) {
            row("Resets", "\(at.formatted(date: .abbreviated, time: .shortened)) · \(countdown)")
          }
          if let pace = LimitRules.paceRemaining(member.window, now: now) { row("Even pace", "\(pace)% left by now") }
          if window.members.count > 1, let reset = window.resets.first(where: { $0.member.account.key == account.key }) {
            row("Restores", "+\(reset.restores)% of pool")
          }
        } else {
          row("Limit", "This account has no \(window.label.lowercased()) window.")
        }
        row("Read", account.limits.checkedAt.formatted(.relative(presentation: .named)))
      }
      if let credits = account.limits.resetCredits, let redeem = account.redeem {
        Divider()
        ForEach(LimitRules.resetChoices(credits, redeem.target, now: now)) { choice in
          HStack {
            Text(choice.summary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button(choice.action) {
              guard let server else { return }
              store.resetResult = nil
              store.pendingReset = .init(choice: choice, serverId: server.id)
              dismiss()
            }
            .disabled(choice.count == 0 || store.redeeming || server == nil)
          }
        }
      }
    }
    .padding(14)
    .frame(width: 320, alignment: .leading)
  }

  private var server: Server? {
    servers.first { $0.id == account.redeem?.environmentId && $0.status == .online }
  }

  private func label(_ text: String) -> some View { Text(text).foregroundStyle(.secondary).gridColumnAlignment(.leading) }

  private func row(_ name: String, _ value: String) -> some View {
    GridRow {
      label(name)
      Text(value).fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }
}

/// A source that only says what is used of each quota.
private struct QuotaView: View {
  let source: LimitSource
  let label: String
  let now: Date

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(label).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
      ForEach(source.quotaAccounts, id: \.id) { account in
        VStack(alignment: .leading, spacing: 8) {
          Text(account.label).fontWeight(.medium)
          ForEach(account.windows, id: \.id) { window in
            VStack(alignment: .leading, spacing: 4) {
              HStack {
                Text(window.label)
                Spacer()
                if let resets = LimitRules.resets(window, now: now) { Text(resets).foregroundStyle(.secondary) }
                Text("\(LimitRules.remaining(window))% left").monospacedDigit()
              }
              LimitBar(remaining: LimitRules.remaining(window), evenPace: LimitRules.paceRemaining(window, now: now))
            }
            .accessibilityElement(children: .combine)
          }
        }
      }
      Text("Read \(source.checkedAt.formatted(.relative(presentation: .named)))").font(.footnote).foregroundStyle(.secondary)
    }
  }
}
