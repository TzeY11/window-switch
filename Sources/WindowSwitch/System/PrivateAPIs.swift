import ApplicationServices
import Carbon
import CoreGraphics
import Darwin
import Foundation

struct SpaceSummary: Sendable {
    let spaceIndexByID: [UInt64: Int]
    let activeSpaceIDs: Set<UInt64>
    let allSpaceIDs: [UInt64]
    let totalSpaceCount: Int

    static let empty = SpaceSummary(
        spaceIndexByID: [:],
        activeSpaceIDs: [],
        allSpaceIDs: [],
        totalSpaceCount: 0
    )
}

final class PrivateAPIs: @unchecked Sendable {
    static let shared = PrivateAPIs()

    private typealias AXUIElementGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias MainConnectionIDFn = @convention(c) () -> UInt32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFn = @convention(c) (UInt32, UInt32, CFArray) -> Unmanaged<CFArray>?
    private typealias CopyWindowsWithOptionsAndTagsFn = @convention(c) (
        UInt32,
        UInt32,
        CFArray,
        UInt32,
        UnsafeMutablePointer<Int64>,
        UnsafeMutablePointer<Int64>
    ) -> Unmanaged<CFArray>?
    private typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFrontProcessWithOptionsFn = @convention(c) (
        UnsafeMutablePointer<ProcessSerialNumber>,
        CGWindowID,
        UInt32
    ) -> CGError
    private typealias PostEventRecordToFn = @convention(c) (
        UnsafeMutablePointer<ProcessSerialNumber>,
        UnsafeMutablePointer<UInt8>
    ) -> CGError

    private let skyLightHandle: UnsafeMutableRawPointer?
    private let axUIElementGetWindowFn: AXUIElementGetWindowFn?
    private let mainConnectionIDFn: MainConnectionIDFn?
    private let copyManagedDisplaySpacesFn: CopyManagedDisplaySpacesFn?
    private let copySpacesForWindowsFn: CopySpacesForWindowsFn?
    private let copyWindowsWithOptionsAndTagsFn: CopyWindowsWithOptionsAndTagsFn?
    private let getProcessForPIDFn: GetProcessForPIDFn?
    private let setFrontProcessWithOptionsFn: SetFrontProcessWithOptionsFn?
    private let postEventRecordToFn: PostEventRecordToFn?

    var hasSpaceAPIs: Bool {
        mainConnectionIDFn != nil && copyManagedDisplaySpacesFn != nil && copySpacesForWindowsFn != nil
    }

    var hasAXWindowIDAPI: Bool {
        axUIElementGetWindowFn != nil
    }

    private init() {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        self.skyLightHandle = handle

        self.axUIElementGetWindowFn = Self.loadSymbol(
            names: ["_AXUIElementGetWindow"],
            handles: [rtldDefault]
        )
        self.mainConnectionIDFn = Self.loadSymbol(
            names: ["SLSMainConnectionID", "CGSMainConnectionID"],
            handles: [handle, rtldDefault]
        )
        self.copyManagedDisplaySpacesFn = Self.loadSymbol(
            names: ["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"],
            handles: [handle, rtldDefault]
        )
        self.copySpacesForWindowsFn = Self.loadSymbol(
            names: ["SLSCopySpacesForWindows", "CGSCopySpacesForWindows"],
            handles: [handle, rtldDefault]
        )
        self.copyWindowsWithOptionsAndTagsFn = Self.loadSymbol(
            names: ["SLSCopyWindowsWithOptionsAndTags", "CGSCopyWindowsWithOptionsAndTags"],
            handles: [handle, rtldDefault]
        )
        self.getProcessForPIDFn = Self.loadSymbol(
            names: ["GetProcessForPID"],
            handles: [rtldDefault]
        )
        self.setFrontProcessWithOptionsFn = Self.loadSymbol(
            names: ["_SLPSSetFrontProcessWithOptions"],
            handles: [handle, rtldDefault]
        )
        self.postEventRecordToFn = Self.loadSymbol(
            names: ["SLPSPostEventRecordTo"],
            handles: [handle, rtldDefault]
        )
    }

    private static func loadSymbol<T>(names: [String], handles: [UnsafeMutableRawPointer?]) -> T? {
        for handle in handles {
            for name in names {
                if let ptr = dlsym(handle, name) {
                    return unsafeBitCast(ptr, to: T.self)
                }
            }
        }
        return nil
    }

    func windowID(for axWindow: AXUIElement) -> CGWindowID? {
        guard let fn = axUIElementGetWindowFn else { return nil }
        var windowID: CGWindowID = 0
        let err = fn(axWindow, &windowID)
        guard err == .success, windowID != 0 else { return nil }
        return windowID
    }

    func allSpacesSummary() -> SpaceSummary {
        guard let connFn = mainConnectionIDFn,
              let displaySpacesFn = copyManagedDisplaySpacesFn else {
            return .empty
        }
        let cid = connFn()
        guard let cfArray = displaySpacesFn(cid)?.takeRetainedValue() else {
            return .empty
        }
        guard let displays = cfArray as? [[String: Any]] else {
            return .empty
        }

        var indexByID: [UInt64: Int] = [:]
        var activeIDs: Set<UInt64> = []
        var orderedIDs: [UInt64] = []
        var nextIndex = 1

        for display in displays {
            if let currentSpace = display["Current Space"] as? [String: Any],
               let currentID = (currentSpace["id64"] as? NSNumber)?.uint64Value {
                activeIDs.insert(currentID)
            }

            if let spaces = display["Spaces"] as? [[String: Any]] {
                for space in spaces {
                    guard let spaceID = (space["id64"] as? NSNumber)?.uint64Value else { continue }
                    if indexByID[spaceID] == nil {
                        indexByID[spaceID] = nextIndex
                        orderedIDs.append(spaceID)
                        nextIndex += 1
                    }
                }
            }
        }

        return SpaceSummary(
            spaceIndexByID: indexByID,
            activeSpaceIDs: activeIDs,
            allSpaceIDs: orderedIDs,
            totalSpaceCount: orderedIDs.count
        )
    }

    func spaceIDs(for windowID: CGWindowID) -> [UInt64] {
        guard let connFn = mainConnectionIDFn,
              let spacesFn = copySpacesForWindowsFn else {
            return []
        }
        let cid = connFn()
        let windowArray = [NSNumber(value: windowID)] as CFArray
        // Mask 0x7 = current space (1) | other spaces (2) | all user spaces (4)
        guard let cfResult = spacesFn(cid, 0x7, windowArray)?.takeRetainedValue() else {
            return []
        }
        guard let numbers = cfResult as? [NSNumber] else { return [] }
        return numbers.map { $0.uint64Value }
    }

    func windowIDsAcrossAllSpaces(using summary: SpaceSummary) -> [CGWindowID] {
        guard let connFn = mainConnectionIDFn,
              let copyWinFn = copyWindowsWithOptionsAndTagsFn,
              !summary.allSpaceIDs.isEmpty else {
            return []
        }
        let cid = connFn()
        let spacesArray = summary.allSpaceIDs.map { NSNumber(value: $0) } as CFArray
        var setTags: Int64 = 0
        var clearTags: Int64 = 0
        // Option 0x2 = include minimized / other space windows in space list
        guard let cfResult = copyWinFn(cid, 0, spacesArray, 0x2, &setTags, &clearTags)?.takeRetainedValue(),
              let numbers = cfResult as? [NSNumber] else {
            return []
        }
        return numbers.map { CGWindowID($0.uint32Value) }
    }

    /// Focuses a specific window of an application (supports cross-Space jumping and single-window raising).
    /// Returns true if the private SkyLight path executed successfully.
    @discardableResult
    func focusSpecificWindow(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let getPSN = getProcessForPIDFn,
              let setFront = setFrontProcessWithOptionsFn else {
            return false
        }

        var psn = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: 0)
        guard getPSN(pid, &psn) == noErr else { return false }

        // kCPSUserGenerated = 0x200
        let err = setFront(&psn, windowID, 0x200)
        guard err == .success else { return false }

        if let postEvent = postEventRecordToFn {
            var bytes = [UInt8](repeating: 0, count: 0xf8)
            bytes[0x04] = 0xf8
            bytes[0x3a] = 0x10
            var wid = windowID
            withUnsafeBytes(of: &wid) { raw in
                for i in 0..<min(4, raw.count) {
                    bytes[0x3c + i] = raw[i]
                }
            }
            for i in 0x20..<0x30 {
                bytes[i] = 0xff
            }
            bytes[0x08] = 0x01
            _ = postEvent(&psn, &bytes)
            bytes[0x08] = 0x02
            _ = postEvent(&psn, &bytes)
        }

        return true
    }
}
