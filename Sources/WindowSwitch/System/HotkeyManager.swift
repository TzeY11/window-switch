import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

enum NavigationDirection: Sendable {
    case left
    case right
    case up
    case down
}

enum HotkeyAction: Sendable {
    case triggerAllWindows(reverse: Bool)
    case triggerSameApp(reverse: Bool)
    case navigate(NavigationDirection)
    case commit
    case cancel
}

/// Runs a dedicated low-latency CGEventTap on a background thread so UI layout spikes never trigger tap timeouts.
final class HotkeyManager: @unchecked Sendable {
    static let shared = HotkeyManager()

    private let stateLock = NSLock()
    private var isSessionActive = false
    private var isRunning = false

    private var eventTap: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?

    private var actionHandler: (@MainActor @Sendable (HotkeyAction) -> Void)?

    private init() {}

    func setActionHandler(_ handler: @escaping @MainActor @Sendable (HotkeyAction) -> Void) {
        stateLock.lock()
        actionHandler = handler
        stateLock.unlock()
    }

    @discardableResult
    func start() -> Bool {
        stateLock.lock()
        if isRunning {
            stateLock.unlock()
            return true
        }
        stateLock.unlock()

        guard AXIsProcessTrusted() else { return false }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
                return manager.handleEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            return false
        }

        stateLock.lock()
        self.eventTap = tap
        self.isRunning = true
        stateLock.unlock()

        let thread = Thread { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let activeTap = self.eventTap
            let runLoop = CFRunLoopGetCurrent()
            self.tapRunLoop = runLoop
            self.stateLock.unlock()

            guard let activeTap else { return }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, activeTap, 0)

            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: activeTap, enable: true)
            CFRunLoopRun()

            CFRunLoopRemoveSource(runLoop, source, .commonModes)
        }
        thread.name = "com.windowswitch.eventtap"
        thread.qualityOfService = .userInteractive
        self.tapThread = thread
        thread.start()

        return true
    }

    func stop() {
        stateLock.lock()
        let tap = eventTap
        let runLoop = tapRunLoop
        eventTap = nil
        tapRunLoop = nil
        isRunning = false
        isSessionActive = false
        stateLock.unlock()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop {
            CFRunLoopStop(runLoop)
        }
        tapThread = nil
    }

    /// Resets active session state when the panel is dismissed via mouse click or external event.
    func markSessionEnded() {
        stateLock.lock()
        isSessionActive = false
        stateLock.unlock()
    }

    private func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stateLock.lock()
            let tap = eventTap
            stateLock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            let flags = event.flags
            let shouldCommit: Bool
            stateLock.lock()
            if isSessionActive && !flags.contains(.maskCommand) {
                isSessionActive = false
                shouldCommit = true
            } else {
                shouldCommit = false
            }
            stateLock.unlock()

            if shouldCommit {
                dispatchAction(.commit)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown {
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags
            let hasCommand = flags.contains(.maskCommand)
            let hasShift = flags.contains(.maskShift)
            let hasDisallowedModifiers = flags.contains(.maskControl) || flags.contains(.maskAlternate)

            // Cmd + Tab (all windows)
            if hasCommand && !hasDisallowedModifiers && keyCode == kVK_Tab {
                stateLock.lock()
                isSessionActive = true
                stateLock.unlock()
                dispatchAction(.triggerAllWindows(reverse: hasShift))
                return nil
            }

            // Cmd + ` (same app windows)
            if hasCommand && !hasDisallowedModifiers && keyCode == kVK_ANSI_Grave {
                stateLock.lock()
                isSessionActive = true
                stateLock.unlock()
                dispatchAction(.triggerSameApp(reverse: hasShift))
                return nil
            }

            stateLock.lock()
            let active = isSessionActive
            stateLock.unlock()

            guard active else {
                return Unmanaged.passUnretained(event)
            }

            switch keyCode {
            case kVK_Escape:
                stateLock.lock()
                isSessionActive = false
                stateLock.unlock()
                dispatchAction(.cancel)
                return nil

            case kVK_Return, kVK_ANSI_KeypadEnter:
                stateLock.lock()
                isSessionActive = false
                stateLock.unlock()
                dispatchAction(.commit)
                return nil

            case kVK_LeftArrow:
                dispatchAction(.navigate(.left))
                return nil

            case kVK_RightArrow:
                dispatchAction(.navigate(.right))
                return nil

            case kVK_UpArrow:
                dispatchAction(.navigate(.up))
                return nil

            case kVK_DownArrow:
                dispatchAction(.navigate(.down))
                return nil

            default:
                break
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func dispatchAction(_ action: HotkeyAction) {
        stateLock.lock()
        let handler = actionHandler
        stateLock.unlock()

        guard let handler else { return }
        // Serial main queue dispatch preserves exact FIFO order (e.g. rapid Cmd+Tab then Cmd release)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                handler(action)
            }
        }
    }
}
