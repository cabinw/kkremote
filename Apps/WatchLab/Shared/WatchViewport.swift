import Foundation

/// Coordinates are relative to the actual window, excluding letterboxing and encoder padding.
struct WatchViewport {
    let canvas: CGSize
    let size: CGSize
    let fitZoom: CGFloat
    let center: CGPoint

    init(canvas: CGSize, aspect: CGFloat, zoom: CGFloat, center requested: CGPoint) {
        self.canvas = canvas
        let fillWidth = max(canvas.width, canvas.height * aspect)
        fitZoom = fillWidth > 0 ? min(canvas.width, canvas.height * aspect) / fillWidth : 1
        let width = fillWidth * max(fitZoom, zoom)
        size = CGSize(width: width, height: width / aspect)
        func clamp(_ value: CGFloat, _ visible: CGFloat, _ content: CGFloat) -> CGFloat {
            let half = min(0.5, visible / max(1, content) / 2)
            return min(1 - half, max(half, value))
        }
        center = CGPoint(x: clamp(requested.x, canvas.width, size.width),
                         y: clamp(requested.y, canvas.height, size.height))
    }

    var origin: CGPoint { CGPoint(x: canvas.width / 2 - size.width * center.x,
                                  y: canvas.height / 2 - size.height * center.y) }
    func point(at location: CGPoint) -> CGPoint {
        CGPoint(x: (location.x - origin.x) / max(1, size.width),
                y: (location.y - origin.y) / max(1, size.height))
    }
    var crop: CGRect {
        CGRect(origin: point(at: .zero), size: CGSize(width: canvas.width / max(1, size.width),
                                                     height: canvas.height / max(1, size.height)))
            .intersection(WatchWire.full)
    }
}
