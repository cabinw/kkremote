import Foundation
import CoreGraphics

enum MiniPadArrowDirection: String, CaseIterable, Codable, Equatable {
    case up, left, right, down

    var symbol: String {
        switch self {
        case .up: return "↑"
        case .left: return "←"
        case .right: return "→"
        case .down: return "↓"
        }
    }

    var keyName: String { rawValue }

    var chineseTitle: String {
        switch self {
        case .up: return "上"
        case .left: return "左"
        case .right: return "右"
        case .down: return "下"
        }
    }
}

enum MiniPadArrowWheelMath {
    static let activationThreshold: CGFloat = 18

    static func direction(for translation: CGSize) -> MiniPadArrowDirection? {
        guard hypot(translation.width, translation.height) >= activationThreshold else { return nil }
        let angle = atan2(translation.height, translation.width)
        if angle >= -.pi / 4 && angle < .pi / 4 {
            return .right
        }
        if angle >= .pi / 4 && angle < 3 * .pi / 4 {
            return .down
        }
        if angle >= -3 * .pi / 4 && angle < -.pi / 4 {
            return .up
        }
        return .left
    }
}

struct MiniPadQueuedKey: Equatable {
    let key: String
    let modifiers: [String]
    let enqueuedAt: TimeInterval
}

/// Bounded FIFO buffer for keys typed while a fast-resumed session is reconnecting.
/// Expired items (> 5 s) are purged first; once at the 32-key cap, additional keys are ignored
/// so the earliest typed prefix stays intact in FIFO order.
struct MiniPadKeyQueue: Equatable {
    static let maxCount = 32
    static let ttlSeconds: TimeInterval = 5.0

    private(set) var items: [MiniPadQueuedKey] = []

    mutating func enqueue(key: String, modifiers: [String], at now: TimeInterval) {
        purgeExpired(at: now)
        guard items.count < Self.maxCount else { return }
        items.append(MiniPadQueuedKey(key: key, modifiers: modifiers, enqueuedAt: now))
    }

    mutating func purgeExpired(at now: TimeInterval) {
        items.removeAll { now - $0.enqueuedAt > Self.ttlSeconds }
    }

    mutating func drainValid(at now: TimeInterval) -> [MiniPadQueuedKey] {
        purgeExpired(at: now)
        let drained = items
        items.removeAll()
        return drained
    }

    mutating func clear() {
        items.removeAll()
    }

    func validCount(at now: TimeInterval) -> Int {
        items.reduce(into: 0) { count, item in
            if now - item.enqueuedAt <= Self.ttlSeconds {
                count += 1
            }
        }
    }
}

enum MiniPadStickyState: Equatable {
    case off
    case once
    case locked
}

struct MiniPadStickyModifiers: Equatable {
    var cmd: MiniPadStickyState = .off
    var ctrl: MiniPadStickyState = .off
    var opt: MiniPadStickyState = .off
    var shift: MiniPadStickyState = .off
    private var lastTap: [String: TimeInterval] = [:]

    func state(for modifier: String) -> MiniPadStickyState {
        switch modifier {
        case "cmd": return cmd
        case "ctrl": return ctrl
        case "opt": return opt
        case "shift": return shift
        default: return .off
        }
    }

    private mutating func setState(_ newState: MiniPadStickyState, for modifier: String) {
        switch modifier {
        case "cmd": cmd = newState
        case "ctrl": ctrl = newState
        case "opt": opt = newState
        case "shift": shift = newState
        default: break
        }
    }

    mutating func tap(_ modifier: String, at now: TimeInterval) {
        guard modifier == "cmd" || modifier == "ctrl" || modifier == "opt" || modifier == "shift" else { return }
        let current = state(for: modifier)
        if current == .once, let previous = lastTap[modifier], now - previous < 0.4 {
            setState(.locked, for: modifier)
            lastTap[modifier] = nil
        } else if current == .off {
            setState(.once, for: modifier)
            lastTap[modifier] = now
        } else {
            setState(.off, for: modifier)
            lastTap[modifier] = nil
        }
    }

    mutating func toggleLock(_ modifier: String) {
        guard modifier == "cmd" || modifier == "ctrl" || modifier == "opt" || modifier == "shift" else { return }
        let current = state(for: modifier)
        setState(current == .locked ? .off : .locked, for: modifier)
        lastTap[modifier] = nil
    }

    mutating func applyAndConsume(to modifiers: [String]) -> [String] {
        var result = modifiers
        for (name, state) in [("ctrl", ctrl), ("opt", opt), ("shift", shift), ("cmd", cmd)] where state != .off {
            if !result.contains(name) {
                result.append(name)
            }
        }
        if ctrl == .once { ctrl = .off; lastTap["ctrl"] = nil }
        if opt == .once { opt = .off; lastTap["opt"] = nil }
        if shift == .once { shift = .off; lastTap["shift"] = nil }
        if cmd == .once { cmd = .off; lastTap["cmd"] = nil }
        return result
    }

    mutating func reset() {
        cmd = .off
        ctrl = .off
        opt = .off
        shift = .off
        lastTap.removeAll()
    }
}
