import SwiftUI

/// Confirmation before ending a session, inside its own row, styled after macOS alerts.
/// Esc cancels; Return doesn't end it (a destructive action is never the default button).
struct StopConfirmation: View {
    let quietFor: TimeInterval     // how long the session has been silent
    let onCancel: () -> Void
    let onStop: () -> Void

    private var detail: String {
        let now = quietFor > 10 * 60
            ? "No activity for \(Session.friendly(quietFor, seconds: false))."
            : "Its work stops right now."
        return now + "\nThe conversation stays saved."
    }

    var body: some View {
        VStack(spacing: 10) {
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
            HStack(spacing: 10) {
                Image(systemName: "stop.fill").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.41))
                    .frame(width: 32, height: 32)
                    .background(AlertButton.red.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("End this session?").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    Button("Cancel", action: onCancel).buttonStyle(AlertButton(destructive: false))
                        .keyboardShortcut(.cancelAction)
                    Button("End", action: onStop).buttonStyle(AlertButton(destructive: true))
                }
            }
        }
        .padding(.top, 4).padding(.bottom, 2)
    }
}

/// A macOS alert button on the panel's black: same width for both, reacts to hover and click.
private struct AlertButton: ButtonStyle {
    static let red = Color(red: 0.83, green: 0.18, blue: 0.16)   // the system red, darker so white text reads well
    let destructive: Bool

    func makeBody(configuration: Configuration) -> some View { Face(destructive: destructive, configuration: configuration) }

    private struct Face: View {
        let destructive: Bool
        let configuration: Configuration
        @State private var over = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: destructive ? .semibold : .medium)).foregroundStyle(.white)
                .frame(width: 76, height: 26)
                .background(destructive ? AlertButton.red : Color.white.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(configuration.isPressed ? Color.black.opacity(0.2) : Color.white.opacity(over ? 0.08 : 0)))
                .contentShape(Rectangle())
                .onHover { over = $0 }
                .animation(.easeOut(duration: 0.12), value: over)
        }
    }
}
