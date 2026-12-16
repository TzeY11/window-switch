import CoreGraphics

struct ThumbnailPolicy {
    private var previousVisible: Set<CGWindowID> = []
    private var previousFocus: CGWindowID?

    mutating func update(visible: Set<CGWindowID>, focus: CGWindowID?) -> Set<CGWindowID> {
        var targets = visible.subtracting(previousVisible)
        // Preserve the last working state of the window the user just left.
        if let previousFocus, previousFocus != focus, visible.contains(previousFocus) {
            targets.insert(previousFocus)
        }
        previousVisible = visible
        previousFocus = focus
        return targets
    }
}
