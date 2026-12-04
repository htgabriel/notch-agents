import SwiftUI

struct NotchView: View {
    @ObservedObject var store: Store
    let notch: CGSize          // physical size of the notch (or of the pill, on screens without one)

    static let wing: CGFloat = 46
    static let expandedWidth: CGFloat = 480
    private var wing: CGFloat { Self.wing }
    private var width: CGFloat {
        store.expanded ? Self.expandedWidth : notch.width + (store.power ? wing * 2 : 0)
    }
    private let spring = Animation.spring(response: 0.36, dampingFraction: 0.84)

    // The window is transparent and has a fixed size; only this black shape animates inside it.
    var body: some View {
        VStack(spacing: 0) {
            Group {
                if store.power { header } else {
                    // switched off: an empty strip the size of the notch that only responds to clicks
                    Color.black.frame(height: notch.height).contentShape(Rectangle())
                        .onTapGesture { store.tapNotch() }
                }
            }
            .frame(width: width)
            if store.expanded {
                panel.frame(width: Self.expandedWidth)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
            }
        }
        .frame(width: width, alignment: .top)
        .background(Color.black)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: store.expanded ? 22 : 12,
                                          bottomTrailingRadius: store.expanded ? 22 : 12))
        .contentShape(Rectangle())
        .onHover { store.hover($0) }
        // Collapse without bounce: with a spring, the shape overshot the notch size and was clipped for an instant.
        .animation(store.expanded ? spring : .spring(response: 0.32, dampingFraction: 1), value: store.expanded)
        .animation(spring, value: store.sessions)
        .animation(spring, value: store.replyingTo)
        .animation(spring, value: store.notice)
        .animation(spring, value: store.confirmingStop)
        .animation(spring, value: store.feedAlerts)
        .animation(spring, value: store.connected)
        .animation(spring, value: store.chatLoginNeeded)
        .animation(spring, value: store.dotLoginNeeded)
        .animation(spring, value: rowsHeight)
        .animation(spring, value: showPrevious)
        .animation(spring, value: store.seen)
        .animation(spring, value: store.power)
        .animation(spring, value: store.muted)
        .animation(spring, value: store.showSettings)
        .animation(spring, value: store.removedMachines)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
    }

    // Strip at notch height: counter on the left, state on the right.
    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "sparkle").font(.system(size: 10, weight: .bold))
                Text("\(store.activeCount)").font(.system(size: 11, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(store.activeCount > 0 ? Color.orange : Color.gray)
            .frame(width: wing)
            Spacer(minLength: notch.width)
            HStack(spacing: 4) {
                if store.muted {
                    Image(systemName: "bell.slash.fill").font(.system(size: 8)).foregroundStyle(.gray)
                }
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    Circle().fill(headerColor(at: ctx.date)).frame(width: 7, height: 7)
                }
            }
            .frame(width: wing)
        }
        .frame(height: notch.height)
    }

    /// Indicator on the right: what needs your attention, in order of urgency. The count on the left already says
    /// how many agents are running, so green only shows when there is just one (the dot then speaks for that session).
    /// Only sessions in the top part of the list count; whatever moved down to "Earlier" lights nothing up.
    private func headerColor(at date: Date) -> Color {
        let cutoff = date.timeIntervalSince1970 * 1000 - store.config.previousAfterMinutes * 60_000
        let current = store.sessions.filter { !store.isPrevious($0, cutoff: cutoff) }
        if current.contains(where: { $0.pending != nil || $0.status == "waiting" }) { return .yellow }   // waiting for an action from you
        if current.contains(where: { $0.status == "error" }) { return .red }
        if current.contains(where: { $0.status == "idle" }) { return .blue }                             // stopped and you haven't seen it yet
        if current.filter({ $0.status == "running" }).count == 1 { return .green }
        return Color.gray.opacity(store.connected ? 0.6 : 1)
    }

    @State private var rowsHeight: CGFloat?

    @State private var showPrevious = false

    // On top, what is happening; below, collapsed, what finished or has been idle for a while.
    private var rows: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let cutoff = ctx.date.timeIntervalSince1970 * 1000 - store.config.previousAfterMinutes * 60_000
            let previous = store.sessions.filter { store.isPrevious($0, cutoff: cutoff) }
                .sorted { ($0.stopped, $0.id) > ($1.stopped, $1.id) }   // most recently stopped first
            let current = store.sessions.filter { !store.isPrevious($0, cutoff: cutoff) }
            VStack(spacing: 6) {
                ForEach(current) { s in SessionRow(store: store, s: s).id(s.id) }
                if current.isEmpty {
                    Text("Nothing in progress.").font(.system(size: 11)).foregroundStyle(.gray)
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                if !previous.isEmpty {
                    Button { showPrevious.toggle() } label: {
                        HStack(spacing: 6) {
                            Text("Earlier").font(.system(size: 11, weight: .semibold))
                            Text("\(previous.count)").font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.white.opacity(0.12), in: Capsule())
                            Spacer()
                            Image(systemName: showPrevious ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showPrevious {
                        ForEach(previous) { s in SessionRow(store: store, s: s).opacity(0.75) }
                    }
                }
            }
        }
    }

    // Settings on the left; mute and power on the right.
    private var controls: some View {
        HStack(spacing: 2) {
            if !store.power {
                Text("Notch is off. Click the notch to open this panel.")
                    .font(.system(size: 11)).foregroundStyle(.gray)
            } else {
                toggle(store.showSettings ? "chevron.left" : "gearshape.fill",
                       store.showSettings ? "Back to the sessions" : "Machines and accounts",
                       tint: .white.opacity(0.7)) { store.replyingTo = nil; store.confirmingStop = nil; store.showSettings.toggle() }
            }
            Spacer()
            if store.power {
                toggle(store.muted ? "bell.slash.fill" : "bell.fill",
                       store.muted ? "Alerts muted: click to turn them back on" : "Mute alerts (no sound, and the panel won't open by itself)",
                       tint: store.muted ? .orange : .white.opacity(0.7)) { store.muted.toggle() }
            }
            toggle("power", store.power ? "Turn the notch off" : "Turn the notch on",
                   tint: store.power ? .white.opacity(0.7) : .green) { store.togglePower() }
        }
    }

    private func toggle(_ name: String, _ help: String, tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(tint).help(help).accessibilityLabel(help)
    }

    @ViewBuilder private var panel: some View {
        if store.power { content } else { controls.padding(.horizontal, 12).padding(.vertical, 8) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            if store.showSettings { SettingsView(store: store) } else { sessionList }
            if let n = store.notice {
                Text(n).font(.system(size: 11)).foregroundStyle(.orange)
            }
            // outside the scroll view: always at the bottom of the panel
            Divider().overlay(Color.white.opacity(0.08)).padding(.top, 2)
            controls
        }
        .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 12)
    }

    private var sessionList: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !store.connected {
                Label("Can't reach the collector", systemImage: "wifi.slash")
                    .font(.system(size: 11)).foregroundStyle(.gray)
            }
            if store.chatLoginNeeded {
                Button { store.loginToChats() } label: {
                    Label("Sign in to claude.ai to follow your conversations", systemImage: "person.crop.circle.badge.plus")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }
            if store.dotLoginNeeded {
                Button { store.loginToDot() } label: {
                    Label("Sign in to ChatGPT to see Dot's real status", systemImage: "person.crop.circle.badge.plus")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }
            ForEach(store.feedAlerts) { alert in
                HStack(spacing: 6) {
                    Image(systemName: alert.kind == .pending ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11)).foregroundStyle(alert.kind == .pending ? Color.yellow : Color.green)
                    Text(alert.kind == .pending ? "Needs you" : "Delivered")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    Text(alert.text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
            }
            if store.sessions.isEmpty {
                Text("No sessions yet.").font(.system(size: 12)).foregroundStyle(.gray)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
            }
            if !store.sessions.isEmpty {
                // Measured height of the list; it only scrolls past the limit.
                ScrollViewReader { proxy in
                    ScrollView {
                        rows.background(GeometryReader { g in
                            Color.clear.preference(key: RowsHeight.self, value: g.size.height)
                        })
                    }
                    // the confirmation grows downwards: on the last visible row, it would be cut off
                    .onChange(of: store.confirmingStop) { _, id in
                        guard let id else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { withAnimation(spring) { proxy.scrollTo(id) } }
                    }
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(rowsHeight ?? CGFloat(store.sessions.count) * 54, 360))
                .onPreferenceChange(RowsHeight.self) { rowsHeight = $0 }
            }
        }
    }
}

struct RowsHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
