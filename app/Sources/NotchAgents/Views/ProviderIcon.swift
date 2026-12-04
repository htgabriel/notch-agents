import SwiftUI

/// Whose session it is, with its state in the corner: a small tile with the brand mark and a colored dot cut into it.
struct ProviderIcon: View {
    let provider: Session.Provider
    let status: Color
    let working: Bool
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        mark
            .frame(width: 22, height: 22)
            .background(tile, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
            .overlay(alignment: .bottomTrailing) {
                ZStack {
                    Circle().fill(Color(white: 0.07)).frame(width: 11, height: 11)   // cutout: separates the dot from the mark
                    Circle().fill(status).frame(width: 7, height: 7)
                        .opacity(working && pulse && !still ? 0.45 : 1)
                        .animation(working && !still ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default, value: pulse)
                }
                .offset(x: 3.5, y: 3.5)
            }
            .padding(.trailing, 3)
            .onAppear { pulse = working }
            .onChange(of: working) { _, on in pulse = on }
            .help(name)
            .accessibilityLabel(name)
    }

    private var name: String {
        switch provider {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .chatgpt: return "ChatGPT"
        case .dot: return "Dot"
        }
    }

    private var tile: AnyShapeStyle {
        switch provider {
        case .claude: return AnyShapeStyle(Color(red: 0.85, green: 0.47, blue: 0.34).opacity(0.2))
        case .codex: return AnyShapeStyle(LinearGradient(colors: [Color(red: 0.49, green: 0.55, blue: 1), Color(red: 0.29, green: 0.27, blue: 0.9)],
                                                         startPoint: .top, endPoint: .bottom))
        case .chatgpt: return AnyShapeStyle(Color.white.opacity(0.94))
        case .dot: return AnyShapeStyle(Color.white.opacity(0.1))
        }
    }

    @ViewBuilder private var mark: some View {
        switch provider {
        case .claude:
            ClaudeBurst().fill(Color(red: 0.88, green: 0.5, blue: 0.37)).frame(width: 15, height: 15)
        case .codex:
            CodexPrompt().stroke(.white, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)).frame(width: 10, height: 7.5)
                .offset(x: -1, y: -1.5)   // away from the dot
        case .chatgpt:
            Image(nsImage: Self.openAI).resizable().renderingMode(.template).foregroundStyle(.black).frame(width: 14, height: 14)
        case .dot:
            Circle().fill(RadialGradient(colors: [.white, Color(red: 0.62, green: 0.83, blue: 1), Color(red: 0.2, green: 0.5, blue: 0.98)],
                                         center: UnitPoint(x: 0.34, y: 0.28), startRadius: 0, endRadius: 10))
                .frame(width: 12, height: 12)
        }
    }

    private static let openAI: NSImage = {
        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='24' viewBox='0 0 24 24'><path d='\(openAIPath)'/></svg>"
        let image = NSImage(data: Data(svg.utf8)) ?? NSImage()
        image.isTemplate = true
        return image
    }()
    private static let openAIPath = "M9.20509 8.76514V6.50548C9.20509 6.31517 9.27649 6.17237 9.44293 6.07733L13.9861 3.46091C14.6046 3.10416 15.342 2.93772 16.103 2.93772C18.9573 2.93772 20.7651 5.14986 20.7651 7.50457C20.7651 7.67101 20.7651 7.86132 20.7412 8.05164L16.0316 5.29243C15.7462 5.12599 15.4607 5.12599 15.1753 5.29243L9.20509 8.76514ZM19.8136 17.566V12.1665C19.8136 11.8334 19.6708 11.5955 19.3854 11.4291L13.4152 7.95637L15.3656 6.83836C15.5321 6.74332 15.6749 6.74332 15.8413 6.83836L20.3845 9.45477C21.6928 10.216 22.5728 11.8334 22.5728 13.4032C22.5728 15.2108 21.5025 16.8759 19.8136 17.5657V17.566ZM7.80173 12.8088L5.8513 11.6671C5.68486 11.5721 5.61346 11.4293 5.61346 11.239V6.00616C5.61346 3.46114 7.56389 1.53436 10.2042 1.53436C11.2033 1.53436 12.1307 1.86746 12.9159 2.46205L8.2301 5.17374C7.94475 5.34018 7.80196 5.57801 7.80196 5.91112V12.809L7.80173 12.8088ZM12 15.2349L9.20509 13.6651V10.3352L12 8.76537L14.7947 10.3352V13.6651L12 15.2349ZM13.7958 22.4659C12.7967 22.4659 11.8693 22.1328 11.0841 21.5382L15.7699 18.8265C16.0553 18.6601 16.198 18.4223 16.198 18.0892V11.1912L18.1723 12.3329C18.3388 12.4279 18.4102 12.5707 18.4102 12.7611V17.9939C18.4102 20.5389 16.4359 22.4657 13.7958 22.4657V22.4659ZM8.15848 17.1617L3.61528 14.5453C2.30696 13.784 1.42701 12.1667 1.42701 10.5969C1.42701 8.76537 2.52115 7.12417 4.20987 6.43431V11.8575C4.20987 12.1906 4.35266 12.4284 4.63802 12.5948L10.5846 16.0437L8.63415 17.1617C8.46771 17.2567 8.32492 17.2567 8.15848 17.1617ZM7.897 21.0626C5.20919 21.0626 3.23488 19.0407 3.23488 16.5432C3.23488 16.3529 3.25875 16.1626 3.2824 15.9723L7.96817 18.684C8.25352 18.8504 8.53911 18.8504 8.82447 18.684L14.7947 15.2351V17.4948C14.7947 17.6851 14.7233 17.8279 14.5568 17.9229L10.0136 20.5394C9.39518 20.8961 8.6578 21.0626 7.89677 21.0626H7.897ZM13.7958 23.8929C16.6739 23.8929 19.0762 21.8475 19.6235 19.1358C22.2874 18.4459 24 15.9484 24 13.4034C24 11.7383 23.2865 10.121 22.002 8.95546C22.121 8.45591 22.1924 7.95637 22.1924 7.45705C22.1924 4.05573 19.4331 1.51048 16.2458 1.51048C15.6037 1.51048 14.9852 1.60553 14.3668 1.81971C13.2963 0.773101 11.8215 0.107117 10.2042 0.107117C7.32606 0.107117 4.92383 2.15259 4.37653 4.86428C1.7126 5.55414 0 8.05164 0 10.5967C0 12.2617 0.713506 13.8791 1.99795 15.0446C1.87904 15.5441 1.80764 16.0437 1.80764 16.543C1.80764 19.9443 4.56685 22.4896 7.75421 22.4896C8.39632 22.4896 9.01478 22.3945 9.63324 22.1803C10.7035 23.2269 12.1783 23.8929 13.7958 23.8929Z"
}

/// Claude's rays: rounded tips, slightly uneven lengths.
private struct ClaudeBurst: Shape {
    private static let rays: [CGFloat] = [1, 0.86, 0.97, 0.88, 1, 0.84, 0.96, 0.9, 1, 0.85, 0.95]

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY), r = min(rect.width, rect.height) / 2
        var path = Path()
        for (i, len) in Self.rays.enumerated() {
            var ray = Path()
            ray.move(to: c)
            let a = CGFloat(i) / CGFloat(Self.rays.count) * 2 * .pi - .pi / 2
            ray.addLine(to: CGPoint(x: c.x + cos(a) * r * len * 0.92, y: c.y + sin(a) * r * len * 0.92))
            path.addPath(ray.strokedPath(StrokeStyle(lineWidth: r * 0.2, lineCap: .round)))
        }
        return path
    }
}

/// The terminal's ">_".
private struct CodexPrompt: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.36, y: r.midY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.move(to: CGPoint(x: r.minX + r.width * 0.56, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        return p
    }
}
