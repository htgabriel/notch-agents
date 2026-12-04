import SwiftUI

/// A question with options from a session: pick here and the answer goes back to Claude.
struct QuestionCard: View {
    let questions: [Question]
    let onAnswer: ([String: String]) -> Void
    @State private var picked: [Int: [String]] = [:]

    private var direct: Bool { questions.count == 1 && questions[0].multiSelect != true }
    private var complete: Bool { questions.indices.allSatisfy { !(picked[$0] ?? []).isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(questions.enumerated()), id: \.offset) { i, q in
                VStack(alignment: .leading, spacing: 4) {
                    if questions.count > 1 || q.multiSelect == true {
                        Text(q.question + (q.multiSelect == true ? "  (select all that apply)" : ""))
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(q.options, id: \.label) { o in option(i, q, o) }
                }
            }
            if !direct {
                Button { send() } label: {
                    Text("Send").font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 14).padding(.vertical, 4)
                        .background(Color.green.opacity(complete ? 0.85 : 0.25), in: Capsule()).foregroundStyle(.black)
                }
                .buttonStyle(.plain).disabled(!complete)
            }
        }
    }

    private func option(_ i: Int, _ q: Question, _ o: Question.Option) -> some View {
        let on = (picked[i] ?? []).contains(o.label)
        return Button {
            if direct { onAnswer([q.question: o.label]); return }
            var cur = picked[i] ?? []
            if q.multiSelect == true {
                if on { cur.removeAll { $0 == o.label } } else { cur.append(o.label) }
            } else { cur = [o.label] }
            picked[i] = cur
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(o.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                if let d = o.description, !d.isEmpty {
                    Text(d).font(.system(size: 10)).foregroundStyle(.white.opacity(0.6)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color.white.opacity(on ? 0.22 : 0.08), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.yellow.opacity(on ? 0.8 : 0), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func send() {
        var out: [String: String] = [:]
        for (i, q) in questions.enumerated() { out[q.question] = (picked[i] ?? []).joined(separator: ", ") }
        onAnswer(out)
    }
}
