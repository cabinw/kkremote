#if os(iOS)
import SwiftUI

private struct MiniPadKeyStyle: ButtonStyle {
    var icon: String?
    var title: String
    var fontSize: CGFloat
    var capHeight: CGFloat
    var radius: CGFloat
    var background: Color = .white
    var foreground: Color = .black
    var showsLanguage = false

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if let icon {
                Image(systemName: icon).font(.system(size: fontSize, weight: .regular))
            } else {
                Text(verbatim: title).font(.system(size: fontSize)).lineLimit(1)
            }
        }
        .foregroundStyle(foreground)
        .frame(maxWidth: .infinity)
        .frame(height: capHeight)
        .background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(background)
                .shadow(color: .black.opacity(0.08), radius: 0.55, x: 0, y: 0.75)
        }
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(MiniPadPalette.edge, lineWidth: 0.6)
        }
        .overlay(alignment: .bottomTrailing) {
            if showsLanguage {
                Text(verbatim: "A").font(.system(size: capHeight * 0.21))
                    .foregroundStyle(Color(white: 0.79))
                    .padding(.trailing, capHeight * 0.10).padding(.bottom, capHeight * 0.10)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            if configuration.isPressed {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.black.opacity(0.13))
            }
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}

struct MiniPadShortcutRow: View {
    var onKey: (String, [String]) -> Void
    var onText: (String) -> Void
    var onDictate: () -> Void

    private struct Shortcut: Identifiable {
        let id: String
        let title: String
        let icon: String?
        let width: CGFloat
        let key: String?
        let modifiers: [String]

        init(_ id: String, _ title: String, _ width: CGFloat, _ key: String?, _ modifiers: [String] = [], icon: String? = nil) {
            self.id = id
            self.title = title
            self.width = width
            self.key = key
            self.modifiers = modifiers
            self.icon = icon
        }
    }

    private static let groups: [[Shortcut]] = [
        [Shortcut("Slash", "/", 44, "/"), Shortcut("At", "@", 44, "2", ["shift"]), Shortcut("Backtick", "`", 44, "`")],
        [Shortcut("Tab", "Tab", 56, "tab"), Shortcut("Copy", "⌘C", 60, "c", ["cmd"]), Shortcut("Paste", "⌘V", 60, "v", ["cmd"])],
        [Shortcut("Escape", "Esc", 44, "escape"), Shortcut("Interrupt", "⌃C", 44, "c", ["ctrl"])],
        [Shortcut("Spotlight", "Spotlight", 50, " ", ["cmd"], icon: "magnifyingglass"),
         Shortcut("InputSource", "Switch input source", 50, " ", ["ctrl"], icon: "globe"),
         Shortcut("Dictate", "Dictate", 50, nil, icon: "mic")]
    ]

    var body: some View {
        GeometryReader { proxy in
            // Leave the same side insets on both sides, including when letterboxing on larger pads.
            let scale = min(1.35, max(0.85, proxy.size.width / 669))
            let contentWidth = 632 * scale
            let h = proxy.size.height
            ScrollView(.horizontal) {
                HStack(spacing: 17 * scale) {
                    ForEach(Self.groups.indices, id: \.self) { index in
                        HStack(spacing: 5 * scale) {
                            ForEach(Self.groups[index]) { shortcut in
                                Button(shortcut.title) {
                                    if let key = shortcut.key { onKey(key, shortcut.modifiers) }
                                    else { onDictate() }
                                }
                                .buttonStyle(MiniPadKeyStyle(icon: shortcut.icon, title: shortcut.title,
                                    fontSize: min(h * 0.43, (index == 0 ? 20 : (shortcut.icon == nil ? 15 : 19)) * scale),
                                    capHeight: min(h, 33.3 * scale), radius: 8 * scale,
                                    background: MiniPadPalette.secondarySurface, foreground: MiniPadPalette.primaryText))
                                .frame(width: shortcut.width * scale, height: h)
                                .accessibilityLabel(shortcut.id == "Copy" || shortcut.id == "Paste" ? shortcut.id : shortcut.title)
                                .accessibilityIdentifier("miniPadShortcut-\(shortcut.id)")
                            }
                        }
                    }
                }
                .frame(minWidth: max(contentWidth, proxy.size.width), alignment: .center)
            }
            .scrollDisabled(contentWidth <= proxy.size.width)
            .scrollIndicators(.hidden)
        }
        .accessibilityIdentifier("miniPadShortcutRow")
    }
}

struct MiniPadKeyboard: View {
    var onKey: (String, [String]) -> Void
    var onText: (String) -> Void
    var onSystemInput: () -> Void
    var onDictate: () -> Void

    private enum Layer { case letters, numbers, symbols }
    private enum Shift { case off, once, locked }
    @State private var layer = Layer.letters
    @State private var shift = Shift.off
    @State private var lastShift: TimeInterval?

    private var rows: [[Character]] {
        switch layer {
        case .letters: return [Array("qwertyuiop"), Array("asdfghjkl"), Array("zxcvbnm")]
        case .numbers: return [Array("1234567890"), Array("-/:;()$&@"), Array(".,?!'\"#")]
        case .symbols: return [Array("[]{}#%^*+="), Array("_\\|~<>€£¥"), Array(".,?!'`•")]
        }
    }

    var body: some View {
        GeometryReader { proxy in
            // Key locations are fractions of the reference keyboard after excluding its accessory and Dock rows.
            let sx = proxy.size.width / 669
            let sy = proxy.size.height / 242
            let scale = min(sx, sy)
            ZStack(alignment: .topLeading) {
                ForEach(0..<3, id: \.self) { row in
                    ForEach(Array(rows[row].enumerated()), id: \.offset) { column, character in
                        let letter = String(character)
                        let title = layer == .letters && shift != .off ? letter.uppercased() : letter
                        let start: CGFloat = [18, 50, 114.3][row]
                        cap(title, id: letter, size: 27, width: 55, x: start + CGFloat(column) * 64.2,
                            y: [0, 63.7, 127.7][row], sx: sx, sy: sy, scale: scale) {
                            type(letter, displayed: title)
                        }
                    }
                }
                cap(layer == .numbers ? "#+=" : "123", icon: layer == .letters ? shiftIcon : nil,
                    id: layer == .letters ? "Shift" : "Symbols", size: 21, width: 74.3,
                    x: 18, y: 127.7, sx: sx, sy: sy, scale: scale) { toggleShift() }
                cap("Delete", icon: "delete.left", id: "Delete", size: 22, width: 74.3,
                    x: 576.7, y: 127.7, sx: sx, sy: sy, scale: scale) { onKey("backspace", []) }
                cap(layer == .letters ? "123" : "ABC", id: "Layout", size: 20, width: 81,
                    x: 18, y: 191.3, sx: sx, sy: sy, scale: scale) {
                    layer = layer == .letters ? .numbers : .letters
                    shift = .off
                    lastShift = nil
                }
                cap("System keyboard", icon: "globe", id: "SystemInput", size: 22, width: 51,
                    x: 108, y: 191.3, sx: sx, sy: sy, scale: scale, action: onSystemInput)
                cap("", id: "Space", size: 20, width: 333, x: 168, y: 191.3,
                    sx: sx, sy: sy, scale: scale) { onKey(" ", []) }
                cap("Dictate", icon: "mic", id: "Dictate", size: 22, width: 51,
                    x: 510, y: 191.3, sx: sx, sy: sy, scale: scale, action: onDictate)
                cap("Return", icon: "magnifyingglass", id: "Return", size: 22, width: 81, x: 570,
                    y: 191.3, sx: sx, sy: sy, scale: scale, primary: true) { onKey("return", []) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPadKeyboard")
    }

    private func cap(_ title: String, icon: String? = nil, id: String, size: CGFloat, width: CGFloat,
                     x: CGFloat, y: CGFloat, sx: CGFloat, sy: CGFloat, scale: CGFloat, primary: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(MiniPadKeyStyle(icon: icon, title: title, fontSize: size * scale, capHeight: 49.5 * sy,
                radius: 12 * scale, background: primary ? Color(red: 0.20, green: 0.46, blue: 0.96) : .white,
                foreground: primary ? .white : MiniPadPalette.primaryText, showsLanguage: id == "Space"))
            .frame(width: width * sx, height: 49.5 * sy)
            .position(x: (x + width / 2) * sx, y: (y + 24.75) * sy)
            .accessibilityLabel(icon == nil && !title.isEmpty ? title : id)
            .accessibilityIdentifier("miniPadKey-\(id)")
    }

    private var shiftIcon: String {
        switch shift {
        case .off: return "shift"
        case .once: return "shift.fill"
        case .locked: return "capslock.fill"
        }
    }

    private func toggleShift() {
        if layer != .letters { layer = layer == .numbers ? .symbols : .numbers; return }
        let now = ProcessInfo.processInfo.systemUptime
        if shift == .once, let lastShift, now - lastShift < 0.4 {
            shift = .locked
        } else {
            shift = shift == .off ? .once : .off
        }
        lastShift = now
    }

    private func type(_ key: String, displayed: String) {
        lastShift = nil
        if layer == .letters {
            onKey(key, shift == .off ? [] : ["shift"])
            if shift == .once { shift = .off }
        } else if let base = Self.shiftedKeys[key] {
            onKey(base, ["shift"])
        } else if key.first?.isASCII == true {
            onKey(key, [])
        } else {
            onText(displayed)
        }
    }

    private static let shiftedKeys = Dictionary(uniqueKeysWithValues:
        zip("~!@#$%^&*()_+{}|:\"<>?", "`1234567890-=[]\\;',./").map { (String($0), String($1)) })
}
#endif
