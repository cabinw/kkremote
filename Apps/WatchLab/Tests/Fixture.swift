import AppKit

// A real, disposable chat field. It never submits to a service or runs commands.
final class Fixture: NSObject {
    let field = NSTextField()
    let status = NSTextField(labelWithString: "尚未收到输入")
    @objc func submit() {
        status.stringValue = "已收到：" + field.stringValue
        if let path = ProcessInfo.processInfo.environment["KK_WATCH_RECEIPT"] {
            try? (field.stringValue + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let fixture = Fixture()
let window = NSWindow(contentRect: NSRect(x: 160, y: 240, width: 520, height: 240),
                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = ProcessInfo.processInfo.environment["KK_WATCH_WINDOW_TITLE"] ?? "KKRemote Watch 输入测试"
fixture.field.frame = NSRect(x: 30, y: 72, width: 460, height: 88)
fixture.field.font = .systemFont(ofSize: 24)
fixture.field.placeholderString = "在这里听写，然后发送"
fixture.field.target = fixture
fixture.field.action = #selector(Fixture.submit)
fixture.status.frame = NSRect(x: 30, y: 12, width: 460, height: 40)
window.contentView?.addSubview(fixture.field)
window.contentView?.addSubview(fixture.status)
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
app.run()
