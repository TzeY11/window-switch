import AppKit

enum MenuBarIcon {
    /// Draws a crisp template icon matching the Window Switch layered-windows motif.
    /// Because `isTemplate = true`, macOS automatically renders it in dark or light ink
    /// to match the active Menu Bar appearance and wallpaper.
    static func makeStatusIcon(hasUpdateBadge: Bool = false) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.set()

            let backRect = NSRect(x: 1.5, y: 2.25, width: 10.25, height: 8.25)
            let frontRect = NSRect(x: 5.75, y: 6.75, width: 10.75, height: 9.0)

            // 1. Back window outline (upper-left)
            let backPath = NSBezierPath(roundedRect: backRect, xRadius: 2.1, yRadius: 2.1)
            backPath.lineWidth = 1.4
            backPath.stroke()

            // Clear the area behind the front window so the overlap reads cleanly
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .clear
            let knockoutRect = frontRect.insetBy(dx: -1.1, dy: -1.1)
            NSBezierPath(roundedRect: knockoutRect, xRadius: 2.8, yRadius: 2.8).fill()
            NSGraphicsContext.restoreGraphicsState()

            // 2. Front active window (lower-right): solid titlebar + crisp frame
            let frontOuter = NSBezierPath(roundedRect: frontRect, xRadius: 2.2, yRadius: 2.2)
            frontOuter.fill()

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .clear
            let innerPane = NSRect(
                x: frontRect.minX + 1.45,
                y: frontRect.minY + 3.25,
                width: frontRect.width - 2.9,
                height: frontRect.height - 4.7
            )
            NSBezierPath(roundedRect: innerPane, xRadius: 1.0, yRadius: 1.0).fill()
            NSGraphicsContext.restoreGraphicsState()

            // 3. Optional subtle update indicator dot at top-right
            if hasUpdateBadge {
                let dotRect = NSRect(x: 13.0, y: 1.25, width: 3.75, height: 3.75)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: dotRect.insetBy(dx: -1.0, dy: -1.0)).fill()
                NSGraphicsContext.restoreGraphicsState()

                NSColor.black.set()
                NSBezierPath(ovalIn: dotRect).fill()
            }

            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Window Switch"
        return image
    }
}
