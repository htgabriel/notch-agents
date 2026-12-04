import SwiftUI

/// What is connected to the notch: machines and accounts, each with its own way out (and back in).
struct SettingsView: View {
    @ObservedObject var store: Store
    @State private var height: CGFloat?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                heading("Machines")
                machines
                heading("Accounts").padding(.top, 6)
                accounts
            }
            .background(GeometryReader { g in Color.clear.preference(key: RowsHeight.self, value: g.size.height) })
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(height ?? 300, 420))
        .onPreferenceChange(RowsHeight.self) { height = $0 }
    }

    @ViewBuilder private var machines: some View {
        note(store.connected ? "Connected to the collector at \(store.config.url)" : "Can't reach the collector at \(store.config.url)")
        ForEach(store.machines) { m in
            let removed = store.removedMachines.contains(m.source)
            row(m.name, removed ? "Removed from this notch. To disconnect it for good, run the installer there with --uninstall" : lastSeen(m),
                dot: removed || m.lastSeen == 0 ? .gray : .green) {
                if removed { button("Add back") { store.restoreMachine(m.source) } }
                else if m.source != "mac" { button("Remove", destructive: true) { store.removeMachine(m.source) } }
            }
            .opacity(removed ? 0.7 : 1)
        }
    }

    @ViewBuilder private var accounts: some View {
        row("Codex and ChatGPT on this Mac", store.config.openai ? "Reads the apps' local files, no sign-in" : "Off",
            dot: store.config.openai ? .green : .gray) {
            button(store.config.openai ? "Turn off" : "Turn on", destructive: store.config.openai) { store.setOpenAI(!store.config.openai) }
        }
        note("Experimental: the sign-ins below use the sites' internal APIs, which can stop working and may go against their terms. The session stays on this Mac.")
        account("ChatGPT (Dot, web and phone)", on: store.config.dotStatus, auth: store.dotAuth,
                idle: store.config.openai ? "Starts when a Dot or a conversation shows up" : "Needs Codex and ChatGPT turned on",
                connect: store.loginToDot, disconnect: store.disconnectDot)
        account("claude.ai conversations", on: store.config.chats, auth: store.chatAuth, idle: "Connecting…",
                connect: store.loginToChats, disconnect: store.disconnectChats)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).foregroundStyle(.gray)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
    }

    /// `auth`: nil while the site hasn't answered yet.
    private func account(_ name: String, on: Bool, auth: Bool?, idle: String,
                         connect: @escaping () -> Void, disconnect: @escaping () -> Void) -> some View {
        row(name, !on ? "Not connected" : auth == true ? "Signed in" : auth == false ? "Signed out" : idle,
            dot: !on ? .gray : auth == true ? .green : .orange) {
            if !on || auth != true { button("Sign in", action: connect) }
            if on { button("Disconnect", destructive: true, action: disconnect) }
        }
    }

    private func lastSeen(_ m: Store.Machine) -> String {
        guard m.lastSeen > 0 else { return "No sessions yet" }
        let ago = Session.friendly(Date().timeIntervalSince1970 - m.lastSeen / 1000, seconds: false)
        return ago == "just now" ? "Active just now" : "Last active \(ago) ago"
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 8).accessibilityAddTraits(.isHeader)
    }

    private func row<Actions: View>(_ title: String, _ detail: String, dot: Color, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 8) {
            Circle().fill(dot).frame(width: 7, height: 7).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
            }
            Spacer(minLength: 4)
            actions()
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func button(_ title: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .medium)).fixedSize()
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.white.opacity(0.14), in: Capsule())
                .foregroundStyle(destructive ? Color(red: 1, green: 0.55, blue: 0.51) : .white)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
