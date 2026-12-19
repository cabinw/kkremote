#if os(iOS)
import SwiftUI
import UIKit

extension View {
    @ViewBuilder
    func miniPadGlass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        let glassTint = Color(red: 0.11, green: 0.12, blue: 0.16).opacity(0.48)
        if #available(iOS 26, *) {
            let style = Glass.regular.tint(glassTint)
            background(shape.fill(Color(red: 0.09, green: 0.10, blue: 0.14).opacity(0.32)))
                .glassEffect(interactive ? style.interactive() : style, in: shape)
        } else {
            background(shape.fill(Color(red: 0.11, green: 0.12, blue: 0.16).opacity(0.62)))
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.22), lineWidth: 0.5))
        }
    }

    @ViewBuilder
    func miniPadClearGlass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? Glass.regular.interactive() : Glass.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.42), lineWidth: 0.6))
        }
    }

    @ViewBuilder
    func miniPadOuterRailGlass<S: InsettableShape>(_ shape: S, interactive: Bool = true) -> some View {
        let rim = shape.strokeBorder(
            LinearGradient(
                colors: [
                    .white.opacity(0.55),
                    .white.opacity(0.16),
                    .white.opacity(0.32)
                ],
                startPoint: .top,
                endPoint: .bottom
            ),
            lineWidth: 0.7
        )
        if #available(iOS 26, *) {
            let style = Glass.clear.tint(.white.opacity(0.08))
            glassEffect(interactive ? style.interactive() : style, in: shape)
                .overlay(rim.allowsHitTesting(false))
        } else {
            background(shape.fill(Color.white.opacity(0.10)))
                .background(.ultraThinMaterial, in: shape)
                .overlay(rim.allowsHitTesting(false))
        }
    }

    @ViewBuilder
    func miniPadToolbarGlass<S: InsettableShape>(_ shape: S, elevated: Bool = false, interactive: Bool = true, lighter: Bool = false) -> some View {
        let tintOpacity = lighter
            ? (elevated ? 0.13 : 0.06)
            : (elevated ? 0.20 : 0.11)
        let fallbackOpacity = lighter
            ? (elevated ? 0.18 : 0.10)
            : (elevated ? 0.26 : 0.16)
        let sheen = shape.fill(
            LinearGradient(
                colors: [
                    .white.opacity(elevated ? (lighter ? 0.15 : 0.22) : (lighter ? 0.09 : 0.14)),
                    .white.opacity(0.02),
                    .white.opacity(elevated ? (lighter ? 0.07 : 0.10) : (lighter ? 0.04 : 0.06))
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        let rim = shape.strokeBorder(
            LinearGradient(
                colors: [
                    .white.opacity(elevated ? 0.68 : 0.44),
                    .white.opacity(0.12),
                    .white.opacity(elevated ? 0.36 : 0.24)
                ],
                startPoint: .top,
                endPoint: .bottom
            ),
            lineWidth: elevated ? 0.9 : 0.7
        )
        if #available(iOS 26, *) {
            let style = Glass.regular.tint(.white.opacity(tintOpacity))
            glassEffect(interactive ? style.interactive() : style, in: shape)
                .overlay(sheen.allowsHitTesting(false))
                .overlay(rim.allowsHitTesting(false))
                .shadow(
                    color: .black.opacity(elevated ? 0.42 : 0),
                    radius: elevated ? 7 : 0,
                    x: elevated ? -3 : 0,
                    y: elevated ? 2 : 0
                )
                .shadow(
                    color: .black.opacity(elevated ? 0.22 : 0),
                    radius: elevated ? 1.5 : 0,
                    x: 0,
                    y: elevated ? 1 : 0
                )
        } else {
            background(shape.fill(Color.white.opacity(fallbackOpacity)))
                .background(.ultraThinMaterial, in: shape)
                .overlay(sheen.allowsHitTesting(false))
                .overlay(rim.allowsHitTesting(false))
                .shadow(
                    color: .black.opacity(elevated ? 0.42 : 0),
                    radius: elevated ? 7 : 0,
                    x: elevated ? -3 : 0,
                    y: elevated ? 2 : 0
                )
                .shadow(
                    color: .black.opacity(elevated ? 0.22 : 0),
                    radius: elevated ? 1.5 : 0,
                    x: 0,
                    y: elevated ? 1 : 0
                )
        }
    }
}

struct MiniPadGlassContainer<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                HStack(spacing: spacing) {
                    content()
                }
            }
        } else {
            HStack(spacing: spacing) {
                content()
            }
        }
    }
}

struct MiniPadWallpaperBackground: View {
    var wallpaperJPEG: Data? = nil
    var previewRGB: Data? = nil
    var previewColumns: Int = 0
    var previewRows: Int = 0

    init(wallpaperJPEG: Data? = nil, previewRGB: Data? = nil, previewColumns: Int = 0, previewRows: Int = 0) {
        self.wallpaperJPEG = wallpaperJPEG
        self.previewRGB = previewRGB
        self.previewColumns = previewColumns
        self.previewRows = previewRows
    }

    var body: some View {
        ZStack {
            fallbackGradient
            if let previewImage = makePreviewImage() {
                Image(uiImage: previewImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .blur(radius: 30)
                    .scaleEffect(1.12)
            }
            if let wallpaperJPEG, let image = UIImage(data: wallpaperJPEG) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var fallbackGradient: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.095, green: 0.145, blue: 0.365),
                    Color(red: 0.195, green: 0.140, blue: 0.480),
                    Color(red: 0.580, green: 0.255, blue: 0.370)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(red: 0.92, green: 0.48, blue: 0.32).opacity(0.65), .clear],
                center: UnitPoint(x: 0.18, y: 0.82),
                startRadius: 0,
                endRadius: 420
            )
            RadialGradient(
                colors: [Color(red: 0.478, green: 0.361, blue: 1.0).opacity(0.75), .clear],
                center: UnitPoint(x: 0.85, y: 0.18),
                startRadius: 0,
                endRadius: 420
            )
            RadialGradient(
                colors: [Color(red: 0.169, green: 0.424, blue: 1.0).opacity(0.70), .clear],
                center: UnitPoint(x: 0.60, y: 0.70),
                startRadius: 0,
                endRadius: 480
            )
            LinearGradient(
                colors: [.clear, .black.opacity(0.38)],
                startPoint: .center,
                endPoint: .bottom
            )
        }
    }

    private func makePreviewImage() -> UIImage? {
        guard previewColumns > 0, previewRows > 0,
              let rgb = previewRGB, rgb.count == previewColumns * previewRows * 3,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: previewColumns,
                  height: previewRows,
                  bitsPerComponent: 8,
                  bytesPerRow: previewColumns * 4,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
              ),
              let dest = context.data?.assumingMemoryBound(to: UInt8.self) else {
            return nil
        }
        rgb.withUnsafeBytes { raw in
            guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = previewColumns * previewRows
            for i in 0..<count {
                dest[i * 4] = src[i * 3]
                dest[i * 4 + 1] = src[i * 3 + 1]
                dest[i * 4 + 2] = src[i * 3 + 2]
                dest[i * 4 + 3] = 255
            }
        }
        guard let cgImage = context.makeImage() else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

#if canImport(WebRTC)
extension MiniPadWallpaperBackground {
    init(wallpaperJPEG: Data? = nil, preview: MiniPadPreview?) {
        self.init(
            wallpaperJPEG: wallpaperJPEG,
            previewRGB: preview?.rgb,
            previewColumns: preview?.columns ?? 0,
            previewRows: preview?.rows ?? 0
        )
    }
}
#endif

struct MiniPadPulseLoadingView: View {
    let statusText: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let wavePeriod: TimeInterval = 3.2
    private static let shimmerPeriod: TimeInterval = 1.9
    private static let baseColor = Color(red: 0.067, green: 0.067, blue: 0.075)
    private static let vignetteColor = Color(red: 0.051, green: 0.055, blue: 0.063)

    private static let latticeMaskTile: UIImage = {
        let tileSize: CGFloat = 8.0
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: tileSize, height: tileSize), format: format)
        return renderer.image { context in
            let cg = context.cgContext
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)
            let radius = 0.42 * tileSize
            let circleRect = CGRect(
                x: tileSize * 0.5 - radius,
                y: tileSize * 0.5 - radius,
                width: radius * 2,
                height: radius * 2
            )
            cg.setFillColor(UIColor(red: 0.075, green: 0.078, blue: 0.090, alpha: 0.86).cgColor)
            cg.fillEllipse(in: circleRect)
        }
    }()

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            let primaryPhase = reduceMotion ? 0.55 : normalizedPhase(now, period: Self.wavePeriod)
            let secondaryPhase = (primaryPhase + 0.5).truncatingRemainder(dividingBy: 1.0)
            let shimmerPhase = reduceMotion ? 0.5 : normalizedPhase(now, period: Self.shimmerPeriod)

            GeometryReader { proxy in
                let size = proxy.size
                let halfDiag = max(1, hypot(size.width, size.height) * 0.5)

                ZStack {
                    Self.baseColor

                    iridescentAuraField(size: size, halfDiag: halfDiag)
                        .mask {
                            ZStack {
                                Color.white.opacity(0.09)
                                radialWaveRing(phase: primaryPhase, halfDiag: halfDiag)
                                if !reduceMotion {
                                    radialWaveRing(phase: secondaryPhase, halfDiag: halfDiag)
                                }
                            }
                            .blur(radius: 28)
                        }

                    Image(uiImage: Self.latticeMaskTile)
                        .resizable(resizingMode: .tile)

                    RadialGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .clear, location: 0.54),
                            .init(color: Self.vignetteColor.opacity(0.75), location: 0.88),
                            .init(color: Self.vignetteColor.opacity(0.96), location: 1.0)
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: halfDiag * 1.08
                    )

                    statusPill(shimmerPhase: shimmerPhase)
                }
                .frame(width: size.width, height: size.height)
                .clipped()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("miniPadConnectionGrid")
        .accessibilityLabel(statusText)
    }

    private func normalizedPhase(_ time: TimeInterval, period: TimeInterval) -> Double {
        let raw = (time / period).truncatingRemainder(dividingBy: 1.0)
        return raw < 0 ? raw + 1.0 : raw
    }

    private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    private func iridescentAuraField(size: CGSize, halfDiag: CGFloat) -> some View {
        let span = max(size.width, size.height)
        return ZStack {
            // Soft slate-indigo / lavender around mid-sides and center bloom
            Color(red: 142.0 / 255.0, green: 134.0 / 255.0, blue: 206.0 / 255.0)

            // Cool silver-lilac along the upper arc
            RadialGradient(
                colors: [
                    Color(red: 186.0 / 255.0, green: 190.0 / 255.0, blue: 210.0 / 255.0).opacity(0.95),
                    .clear
                ],
                center: UnitPoint(x: 0.50, y: 0.14),
                startRadius: 0,
                endRadius: max(halfDiag * 0.85, span * 0.55)
            )

            // Cool ice-blue / steel-cyan toward bottom-left
            RadialGradient(
                colors: [
                    Color(red: 112.0 / 255.0, green: 168.0 / 255.0, blue: 232.0 / 255.0).opacity(0.95),
                    .clear
                ],
                center: UnitPoint(x: 0.16, y: 0.86),
                startRadius: 0,
                endRadius: max(halfDiag * 0.82, span * 0.54)
            )

            // Cool ice-blue / steel-cyan toward bottom-right
            RadialGradient(
                colors: [
                    Color(red: 112.0 / 255.0, green: 168.0 / 255.0, blue: 232.0 / 255.0).opacity(0.90),
                    .clear
                ],
                center: UnitPoint(x: 0.84, y: 0.85),
                startRadius: 0,
                endRadius: max(halfDiag * 0.80, span * 0.52)
            )
        }
    }

    private func radialWaveRing(phase p: Double, halfDiag: CGFloat) -> some View {
        let fadeIn = smoothstep(0.0, 0.16, p)
        let fadeOut = 1.0 - smoothstep(0.72, 1.0, p)
        let envelope = fadeIn * fadeOut * (reduceMotion ? 0.52 : 0.64)
        let ringRadius = 0.06 + pow(p, 0.88) * 1.12
        let sigma = 0.22
        let maxNormalized = 1.38
        let stopCount = 20
        let stops: [Gradient.Stop] = (0...stopCount).map { index in
            let location = Double(index) / Double(stopCount)
            let d = location * maxNormalized
            let gaussian = exp(-pow((d - ringRadius) / sigma, 2.0))
            return Gradient.Stop(color: .white.opacity(envelope * gaussian), location: location)
        }
        return RadialGradient(
            stops: stops,
            center: .center,
            startRadius: 0,
            endRadius: halfDiag * maxNormalized
        )
    }

    @ViewBuilder
    private func statusPill(shimmerPhase: Double) -> some View {
        let pillShape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let label = Text(verbatim: statusText)
            .font(.system(size: 13.5, weight: .medium))
            .lineLimit(2)
            .multilineTextAlignment(.center)

        Group {
            if reduceMotion {
                label.foregroundStyle(.white.opacity(0.78))
            } else {
                let sweepCenter = -0.45 + shimmerPhase * 1.90
                label
                    .foregroundStyle(.white.opacity(0.45))
                    .overlay {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .white.opacity(0.95), location: 0.5),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: UnitPoint(x: sweepCenter - 0.35, y: 0.5),
                            endPoint: UnitPoint(x: sweepCenter + 0.35, y: 0.5)
                        )
                        .mask(label)
                    }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(pillShape.fill(Color(red: 0.065, green: 0.065, blue: 0.072).opacity(0.92)))
        .overlay(pillShape.stroke(.white.opacity(0.09), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.65), radius: 14, y: 3)
        .padding(.horizontal, 24)
    }
}

struct MiniPadGlassRingView: View {
    let hostName: String
    let statusText: String
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotationAngle: Double = 0
    @State private var shimmerPhase: CGFloat = -1

    private static let ringColors: [Color] = [
        Color(red: 0.478, green: 0.361, blue: 1.0),
        Color(red: 0.169, green: 0.608, blue: 1.0),
        Color(red: 0.435, green: 0.941, blue: 0.816),
        Color(red: 1.0, green: 0.702, blue: 0.420),
        Color(red: 1.0, green: 0.420, blue: 0.604),
        Color(red: 0.478, green: 0.361, blue: 1.0)
    ]

    private var displayHost: String {
        let trimmed = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Mac" : trimmed
    }

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(
                        AngularGradient(
                            colors: Self.ringColors,
                            center: .center,
                            angle: .degrees(reduceMotion ? 0 : rotationAngle)
                        )
                    )
                    .frame(width: 144, height: 144)
                    .blur(radius: 10)
                    .opacity(0.9)

                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 120, height: 120)
                    .overlay {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [.white.opacity(0.25), .white.opacity(0.04)],
                                    center: UnitPoint(x: 0.35, y: 0.30),
                                    startRadius: 0,
                                    endRadius: 72
                                )
                            )
                    }
                    .overlay {
                        Circle()
                            .stroke(.white.opacity(0.35), lineWidth: 0.8)
                    }

                Image(systemName: "laptopcomputer")
                    .font(.system(size: 46, weight: .light))
                    .foregroundStyle(.white)
            }

            VStack(spacing: 6) {
                Text(verbatim: displayHost)
                    .font(.system(size: 22, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(.white)

                shimmerStatus
            }

            Button(action: onCancel) {
                Text("取消")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 20)
                    .frame(height: 38)
                    .miniPadGlass(Capsule(), interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("miniPadConnectCancel")
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 3.2).repeatForever(autoreverses: false)) {
                rotationAngle = 360
            }
            withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) {
                shimmerPhase = 1
            }
        }
    }

    @ViewBuilder
    private var shimmerStatus: some View {
        let base = Text(verbatim: statusText)
            .font(.system(size: 14))
        if reduceMotion {
            base.foregroundStyle(.white.opacity(0.75))
        } else {
            base
                .foregroundStyle(.white.opacity(0.55))
                .overlay {
                    LinearGradient(
                        colors: [.clear, .white, .clear],
                        startPoint: UnitPoint(x: shimmerPhase - 0.35, y: 0.5),
                        endPoint: UnitPoint(x: shimmerPhase + 0.35, y: 0.5)
                    )
                    .mask(base)
                }
        }
    }
}

struct MiniPadRecoveryPill: View {
    let hostName: String
    let elapsed: TimeInterval
    let recovered: Bool

    private var displayHost: String {
        let trimmed = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Mac" : trimmed
    }

    private var formattedElapsed: String {
        String(format: "%.1f s", max(0, elapsed))
    }

    var body: some View {
        HStack(spacing: 9) {
            if recovered {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(red: 0.494, green: 0.890, blue: 0.604))
                Text(verbatim: "已恢复 \(formattedElapsed)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
            } else {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(0.75)
                    .frame(width: 14, height: 14)
                Text(verbatim: "正在恢复 · \(displayHost)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                Text(verbatim: formattedElapsed)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.6))
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .miniPadGlass(Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("miniPadRecoveryPill")
    }
}

struct MiniPadQueuedKeysPill: View {
    let count: Int

    var body: some View {
        Text(verbatim: "已排队 \(count) 个按键 · 恢复后发送")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.82))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .miniPadGlass(Capsule())
            .accessibilityIdentifier("miniPadQueuedKeysPill")
    }
}
#endif
