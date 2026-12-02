#if os(iOS)
import SwiftUI

/// Covers the live surface until a real frame is on screen. Mount a fresh view per connection.
struct MiniPadConnectionGrid: View {
    let preview: MiniPadPreview?
    var sourceAspect: CGFloat? = nil
    let liveReady: Bool
    let onRevealed: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var palette: DesktopPalette?
    @State private var arrival: Date?
    @State private var settled = false
    @State private var opacity = 1.0
    @State private var revealed = false

    private struct Phase: Equatable {
        let preview: MiniPadPreview?
        let live: Bool
        let reduced: Bool
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || settled)) { tick in
            let elapsed = reduceMotion ? 0.71 : max(0, tick.date.timeIntervalSince(start))
            let fill = arrival.map { reduceMotion || settled ? 1 : max(0, tick.date.timeIntervalSince($0) / DesktopPalette.duration) }
            Canvas(opaque: true) { context, size in
                let bounds = CGRect(origin: .zero, size: size)
                context.fill(Path(bounds), with: .color(.black))
                guard size.width > 0, size.height > 0 else { return }
                let rect = pictureRect(in: bounds)
                if (fill ?? 0) < 1 {
                    SignalField.draw(in: &context, rect: bounds, time: elapsed)
                    if let fill, rect != bounds {
                        var matte = Path(bounds)
                        matte.addRect(rect)
                        context.fill(matte, with: .color(.black.opacity(eased(fill))), style: FillStyle(eoFill: true))
                    }
                }
                if let palette, let fill {
                    context.clip(to: Path(rect))
                    palette.draw(in: &context, rect: rect, progress: min(1, fill))
                }
            }
        }
        .opacity(opacity)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Connecting to the Mac desktop")
        .accessibilityIdentifier("miniPadConnectionGrid")
        .task(id: Phase(preview: preview, live: liveReady, reduced: reduceMotion)) {
            await updatePhase()
        }
    }

    private func pictureRect(in bounds: CGRect) -> CGRect {
        let aspect = palette?.aspect ?? sourceAspect ?? (bounds.width / bounds.height)
        guard aspect.isFinite, aspect > 0 else { return bounds }
        let width = min(bounds.width, bounds.height * aspect)
        let height = width / aspect
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    @MainActor
    private func updatePhase() async {
        guard !revealed else { return }
        if opacity < 1 { opacity = 1 }

        if let preview, preview.isValid {
            if palette?.source != preview {
                palette = DesktopPalette(preview)
                // Even a local Host can deliver its preview while the keyboard is still entering.
                arrival = reduceMotion ? Date() : max(Date(), start.addingTimeInterval(0.42))
                settled = false
            }
        } else {
            palette = nil
            arrival = nil
            settled = false
        }

        do {
            if let arrival {
                let remaining = DesktopPalette.duration + arrival.timeIntervalSinceNow
                if !reduceMotion, remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
                try Task.checkCancellation()
                settled = true
            } else if liveReady && !reduceMotion {
                // Allow an in-flight thumbnail to arrive. Earlier Hosts can still reveal their first frame.
                try await Task.sleep(for: .milliseconds(420))
            }
            guard liveReady else { return }
            try Task.checkCancellation()
            let duration = reduceMotion ? 0.16 : 0.72
            withAnimation(.easeInOut(duration: duration)) { opacity = 0 }
            try await Task.sleep(for: .seconds(duration))
            try Task.checkCancellation()
            revealed = true
            onRevealed()
        } catch {
            return
        }
    }
}

private struct DesktopPalette {
    static let duration = 1.30
    let source: MiniPadPreview
    let colors: [Color]
    var aspect: CGFloat { CGFloat(source.sourceAspectRatio) }

    init(_ source: MiniPadPreview) {
        self.source = source
        let bytes = Array(source.rgb)
        colors = stride(from: 0, to: bytes.count, by: 3).map { i in
            Color(.sRGB, red: Double(bytes[i]) / 255, green: Double(bytes[i + 1]) / 255,
                  blue: Double(bytes[i + 2]) / 255)
        }
    }

    func draw(in context: inout GraphicsContext, rect: CGRect, progress: Double) {
        let width = rect.width / CGFloat(source.columns)
        let height = rect.height / CGFloat(source.rows)
        for row in 0..<source.rows {
            for col in 0..<source.columns {
                let index = row * source.columns + col
                let cell = CGRect(x: rect.minX + CGFloat(col) * width, y: rect.minY + CGFloat(row) * height,
                                  width: width + 0.35, height: height + 0.35)
                let color = GraphicsContext.Shading.color(colors[index])
                if progress >= 1 {
                    context.fill(Path(cell), with: color)
                    continue
                }
                let y = (Double(row) + 0.5) / Double(source.rows)
                let x = (Double(col) + 0.5) / Double(source.columns)
                // A front moves down the desktop; nearby cells arrive in a repeatable, uneven order.
                let arrival = (0.57 * y + 0.10 * x + 0.33 * noise(index)) * 0.76
                let local = eased((progress - arrival) / 0.24)
                guard local > 0 else { continue }
                if local >= 1 {
                    context.fill(Path(cell), with: color)
                } else {
                    var layer = context
                    layer.opacity = local
                    let inset = CGFloat((1 - local) * 0.37)
                    let tile = cell.insetBy(dx: width * inset, dy: height * inset)
                    let radius = min(tile.width, tile.height) * CGFloat(1 - local) * 0.49
                    layer.fill(Path(roundedRect: tile, cornerRadius: radius), with: color)
                }
            }
        }
    }
}

private enum SignalField {
    static let background = Color(.sRGB, red: 0.055, green: 0.018, blue: 0.090)
    // Left lobe, violet trough, warm right edge from the reference clip.
    static let tones = [
        (0.74, 0.51, 0.95), (0.89, 0.73, 1.00), (0.94, 0.83, 1.00), (0.83, 0.62, 1.00),
        (0.65, 0.39, 0.96), (0.47, 0.19, 0.78), (0.54, 0.23, 0.77), (0.65, 0.32, 0.71),
        (0.85, 0.45, 0.69), (0.98, 0.65, 0.68), (1.00, 0.76, 0.62), (0.94, 0.57, 0.45)
    ]
    static let levels = 8
    static let inks: [GraphicsContext.Shading] = tones.flatMap { red, green, blue in
        (0..<levels).map { step in
            .color(Color(.sRGB, red: red, green: green, blue: blue, opacity: Double(step + 1) / Double(levels)))
        }
    }

    static func draw(in context: inout GraphicsContext, rect: CGRect, time: Double) {
        context.fill(Path(rect), with: .color(background))
        let inset = min(rect.width, rect.height) * 0.075
        let field = rect.insetBy(dx: inset, dy: inset)
        let pitch = max(4, max(field.width, field.height) / 64)
        let columns = max(1, Int(field.width / pitch))
        let rows = max(1, Int(field.height / pitch))
        let cycle = time.truncatingRemainder(dividingBy: 2.5) / 2.5
        let head = cycle * 1.75 + 0.02
        let seedStrength = 1 - eased((cycle - 0.03) / 0.24) + eased((cycle - 0.91) / 0.09)
        let tails = eased((cycle - 0.23) / 0.46) * (1 - eased((cycle - 0.76) / 0.24))
        let origin = CGPoint(x: rect.midX - CGFloat(columns - 1) * pitch / 2,
                             y: rect.midY - CGFloat(rows - 1) * pitch / 2)
        var paths = [Path](repeating: Path(), count: inks.count)

        for col in 0..<columns {
            let x = (Double(col) + 0.5) / Double(columns)
            let lobe = 0.42 + 0.53 * pow(abs(cos((x - 0.20) * .pi * 1.32)), 2.0)
            let leftSeed = max(0, 1 - x / 0.23)
            let rightSeed = max(0, (x - 0.85) / 0.15)
            let crest = 0.12 * sin(x * .pi * 1.9 - 0.5)
            let hue = min(tones.count - 1, Int(x * Double(tones.count)))
            let px = origin.x + CGFloat(col) * pitch
            for row in 0..<rows {
                let y = (Double(row) + 0.5) / Double(rows)
                let grain = noise(row * columns + col)
                let distance = head - (y * 0.94 + crest - lobe * 0.19 + (grain - 0.5) * 0.21)
                let envelope = eased((distance + 0.10) / 0.19) * (1 - eased((distance - 0.17) / 0.71))
                let seed = leftSeed * max(0, 1 - abs(y - 0.25) * 4.3)
                    + rightSeed * max(0, 1 - abs(y - 0.56) * 4.7)
                let light = 0.045 + lobe * (0.20 + 0.98 * grain) * max(envelope, seed * seedStrength)
                guard light > 0.078 else { continue }
                let level = min(levels - 1, Int(light * Double(levels)))
                let diameter = pitch * CGFloat(0.32 + 0.38 * min(1, light))
                let length = diameter + pitch * CGFloat(1.52 * tails * envelope * (0.4 + grain * 0.6))
                let dot = CGRect(x: px - diameter / 2, y: origin.y + CGFloat(row) * pitch - length / 2,
                                 width: diameter, height: length)
                paths[hue * levels + level].addRoundedRect(in: dot, cornerSize: CGSize(width: diameter / 2, height: diameter / 2))
            }
        }
        for index in paths.indices where !paths[index].isEmpty {
            context.fill(paths[index], with: inks[index])
        }
    }
}

/// Stable noise keeps the same pixel at the same place throughout a connection.
private func noise(_ index: Int) -> Double {
    var value = UInt32(truncatingIfNeeded: index) &+ 0x9e3779b9
    value ^= value >> 16
    value = value &* 0x85ebca6b
    value ^= value >> 13
    return Double(value & 0xffff) / 65535
}

private func eased(_ value: Double) -> Double {
    let t = min(1, max(0, value))
    return t * t * (3 - 2 * t)
}
#endif
