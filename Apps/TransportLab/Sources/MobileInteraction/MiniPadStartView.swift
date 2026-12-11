#if os(iOS)
import SwiftUI

enum MiniPadPalette {
    static let surface = Color(.sRGB, white: 245 / 255, opacity: 1)
    static let secondarySurface = Color(.sRGB, white: 235 / 255, opacity: 1)
    static let primaryText = Color(.sRGB, white: 24 / 255, opacity: 1)
    static let secondaryText = Color(.sRGB, white: 96 / 255, opacity: 1)
    static let edge = Color.black.opacity(0.10)
}

struct MiniPadStartView: View {
    let hostName: String
    var notice: String? = nil
    let connect: () -> Void
    let settings: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var startSurface: Color {
        colorScheme == .dark ? Color(uiColor: .systemBackground) : MiniPadPalette.surface
    }

    private var cardSurface: Color {
        colorScheme == .dark ? Color(uiColor: .secondarySystemBackground) : MiniPadPalette.secondarySurface
    }

    private var cardFooterSurface: Color {
        colorScheme == .dark ? Color(uiColor: .tertiarySystemBackground) : .white
    }

    private var primaryText: Color {
        colorScheme == .dark ? .primary : MiniPadPalette.primaryText
    }

    private var secondaryText: Color {
        colorScheme == .dark ? .secondary : MiniPadPalette.secondaryText
    }

    private var cardEdge: Color {
        colorScheme == .dark ? Color.white.opacity(0.14) : MiniPadPalette.edge
    }

    private var title: String {
        let name = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "My Mac" : name
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let preferred = min(width * 0.43, height * 0.53)
            let side = max(1, min(width - 32, max(160, min(typeSize.isAccessibilitySize ? 300 : 236, preferred))))

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 4) {
                    Text("Connect to a Mac")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button(action: settings) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(secondaryText)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Connection settings")
                    .accessibilityIdentifier("miniPadSettings")
                }

                Button(action: connect) {
                    VStack(spacing: 0) {
                        MacCardArtwork()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityHidden(true)

                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: title)
                                    .font(.headline)
                                    .foregroundStyle(primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("Mac desktop")
                                    .font(.subheadline)
                                    .foregroundStyle(secondaryText)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.right")
                                .font(.body.weight(.medium))
                                .foregroundStyle(secondaryText)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 15)
                        .padding(.vertical, 12)
                        .background(cardFooterSurface)
                    }
                    .frame(width: side, height: side)
                    .background(cardSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(cardEdge, lineWidth: 1)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(MacCardButtonStyle(reduceMotion: reduceMotion))
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Connect to \(title)")
                .accessibilityHint("Opens the Mac desktop connection.")
                .accessibilityIdentifier("phoneConnect")

                if let notice, !notice.isEmpty {
                    Text(verbatim: notice)
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(startSurface.ignoresSafeArea())
    }
}

private struct MacCardButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.035 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// A device illustration for the saved connection. It can be shown before the Host shares a frame.
private struct MacCardArtwork: View {
    var body: some View {
        Canvas { context, size in
            let violet = Color(red: 0.68, green: 0.53, blue: 0.95)
            let gold = Color(red: 0.99, green: 0.65, blue: 0.46)

            let width = min(size.width * 0.68, size.height * 1.22)
            guard width > 0 else { return }
            let height = width * 0.62
            let lid = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2 - width * 0.025,
                             width: width, height: height)
            let radius = width * 0.049
            context.fill(Path(roundedRect: lid, cornerRadius: radius), with: .linearGradient(
                Gradient(colors: [Color(white: 0.54), Color(white: 0.17)]),
                startPoint: CGPoint(x: lid.minX, y: lid.minY), endPoint: CGPoint(x: lid.maxX, y: lid.maxY)))
            let screen = lid.insetBy(dx: max(1, width * 0.012), dy: max(1, width * 0.012))
            let glass = Path(roundedRect: screen, cornerRadius: radius * 0.78)
            context.fill(glass, with: .color(Color(red: 0.055, green: 0.025, blue: 0.10)))

            var pixels = context
            pixels.clip(to: glass)
            let step = screen.width / 40
            for row in 0..<Int(ceil(screen.height / step)) {
                for column in 0..<40 {
                    let x = (CGFloat(column) + 0.5) / 40
                    let y = (CGFloat(row) + 0.5) * step / screen.height
                    let wave = 0.58 - 0.24 * cos(x * 4.6)
                    let ribbon = exp(-pow((y - wave) * 3.3, 2))
                    let grain = 0.77 + 0.23 * sin(CGFloat(column * 17 + row * 7))
                    let opacity = 0.06 + 0.77 * ribbon * grain
                    let dot = CGRect(x: screen.minX + CGFloat(column) * step, y: screen.minY + CGFloat(row) * step,
                                     width: step * 0.72, height: step * 0.72)
                    pixels.fill(Path(ellipseIn: dot), with: .color((x > 0.82 && y > 0.56 ? gold : violet).opacity(opacity)))
                }
            }

            let base = CGRect(x: lid.minX - width * 0.085, y: lid.maxY + width * 0.012,
                              width: width * 1.17, height: width * 0.032)
            context.fill(Path(roundedRect: base, cornerRadius: base.height / 2), with: .linearGradient(
                Gradient(colors: [Color(white: 0.54), Color(white: 0.21)]),
                startPoint: CGPoint(x: base.midX, y: base.minY), endPoint: CGPoint(x: base.midX, y: base.maxY)))
        }
    }
}
#endif
