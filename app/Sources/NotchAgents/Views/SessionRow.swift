import SwiftUI

struct SessionRow: View {
    @ObservedObject var store: Store
    let s: Session
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ProviderIcon(provider: s.provider, status: color, working: s.status == "running")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(store.title(for: s)).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        if s.source != "dot" {   // the title is already "Dot"
                            Text(s.source.uppercased())
                                .font(.system(size: 8, weight: .bold))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Color.white.opacity(0.14), in: Capsule())
                                .foregroundStyle(.white.opacity(0.75))
                                .fixedSize()
                        }
                        // Working: how long the turn has been running. Stopped: how long ago.
                        // Updates every second only during the first minute of a turn; after that, every 20 s.
                        TimelineView(.periodic(from: .now, by: s.isActive && Date().timeIntervalSince(s.turnStart) < 60 ? 1 : 20)) { ctx in
                            Text(s.timeLabel(at: ctx.date)).monospacedDigit()
                        }
                        .font(.system(size: 10)).foregroundStyle(.gray)
                    }
                    Text(s.subtitle).font(.system(size: 11, design: s.pending != nil ? .monospaced : .default))
                        .foregroundStyle(.white.opacity(0.65)).lineLimit(s.pending != nil ? 3 : 1)
                }
                Spacer(minLength: 4)
                if store.stopping.contains(s.id) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
                        Text("Ending…").font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                    }
                    .padding(.trailing, 4).frame(height: 24)
                } else if s.pending == nil, !confirming { actions }   // while confirming, only the two choices
            }
            if let qs = s.pending?.questions, !qs.isEmpty {
                QuestionCard(questions: qs) { store.answer(s, $0) }
                HStack { Spacer(); openButton }
            } else if s.pending != nil {
                HStack(spacing: 8) {
                    pill("Approve", .green) { store.decide(s, allow: true) }
                    pill("Deny", .red) { store.decide(s, allow: false) }
                    Spacer()
                    openButton
                }
            }
            if confirming {
                StopConfirmation(quietFor: Date().timeIntervalSince1970 - s.updatedAt / 1000,
                                 onCancel: { store.confirmingStop = nil }, onStop: { store.stop(s) })
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
            if store.replyingTo == s.id {
                HStack(spacing: 6) {
                    TextField("Message the agent…", text: $text)
                        .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(.white)
                        .padding(6).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        .focused($focused)
                        .onSubmit(submit)
                        // the panel only becomes the key window shortly after the field opens; focusing earlier has no effect
                        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { focused = true } }
                    icon("xmark", "Cancel") { store.replyingTo = nil }
                }
            }
        }
        .padding(8)
        .background(Color.white.opacity(s.pending != nil || confirming ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private var confirming: Bool { store.confirmingStop == s.id && s.isActive && s.pending == nil }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        text = ""
        store.reply(s, text: t)
    }

    private var actions: some View {
        HStack(spacing: 2) {
            if s.controllable {
                icon("bubble.left", "Reply") { store.replyingTo = s.id }
                if s.isActive {
                    icon("stop.fill", "End session…") { store.replyingTo = nil; store.confirmingStop = s.id }
                }
            }
            openButton
            if !s.isActive { icon("xmark", "Remove from list") { store.dismiss(s) } }
        }
    }

    private var color: Color {
        switch s.status {
        case "running": return .green
        case "waiting": return .yellow
        case "error": return .red
        case "idle": return .blue
        default: return .gray
        }
    }

    // Mac: opens the session in a terminal. Collector's machine: follows the turn's transcript live (read-only).
    @ViewBuilder private var openButton: some View {
        if s.source == "vps" {
            icon("eye", s.transcriptPath != nil ? "Follow live in the terminal" : "No transcript to follow yet",
                 enabled: s.transcriptPath != nil) { store.open(s) }
        } else if s.controllable && s.source != "mac" {
            let ok = store.config.sshHosts[s.source] != nil
            icon("terminal", ok ? "Resume in a terminal over ssh" : "No ssh host configured for this machine", enabled: ok) { store.open(s) }
        } else {
            icon("arrow.up.right", "Go to conversation") { store.open(s) }
        }
    }

    private func icon(_ name: String, _ help: String, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11, weight: .medium))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.white.opacity(enabled ? 0.8 : 0.22)).disabled(!enabled).help(help)
    }

    private func pill(_ title: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(tint.opacity(0.85), in: Capsule()).foregroundStyle(.black)
        }
        .buttonStyle(.plain)
    }
}
