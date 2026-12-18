import AppKit

@MainActor
enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let die = NSBezierPath()
            die.move(to: NSPoint(x: 9, y: 1.2))
            die.line(to: NSPoint(x: 16.1, y: 5.3))
            die.line(to: NSPoint(x: 16.1, y: 12.7))
            die.line(to: NSPoint(x: 9, y: 16.8))
            die.line(to: NSPoint(x: 1.9, y: 12.7))
            die.line(to: NSPoint(x: 1.9, y: 5.3))
            die.close()
            die.lineWidth = 1.3
            die.lineJoinStyle = .round

            let facets = NSBezierPath()
            facets.move(to: NSPoint(x: 1.9, y: 12.7))
            facets.line(to: NSPoint(x: 9, y: 1.2))
            facets.line(to: NSPoint(x: 16.1, y: 12.7))
            facets.close()
            facets.move(to: NSPoint(x: 1.9, y: 5.3))
            facets.line(to: NSPoint(x: 5.56, y: 6.99))
            facets.move(to: NSPoint(x: 16.1, y: 5.3))
            facets.line(to: NSPoint(x: 12.44, y: 6.99))
            facets.move(to: NSPoint(x: 9, y: 12.7))
            facets.line(to: NSPoint(x: 9, y: 16.8))
            facets.lineWidth = 0.9
            facets.lineJoinStyle = .round

            let one = NSBezierPath()
            one.move(to: NSPoint(x: 7.6, y: 8))
            one.line(to: NSPoint(x: 9.1, y: 6.7))
            one.line(to: NSPoint(x: 9.1, y: 10.8))
            one.move(to: NSPoint(x: 7.65, y: 10.8))
            one.line(to: NSPoint(x: 10.5, y: 10.8))
            one.lineWidth = 1.55
            one.lineCapStyle = .round
            one.lineJoinStyle = .round

            NSColor.black.setStroke()
            die.stroke()
            facets.stroke()
            one.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
