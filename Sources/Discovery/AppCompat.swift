import Foundation
import ApplicationServices
import AXCore

/// Chromium / Electron detection and the AXManualAccessibility handshake. Scoped strictly to the frontmost app.
public struct AppCompatConfig: Sendable, Hashable {
    /// Bundle IDs the user opted into AXEnhancedUserInterface (last resort, sticky, breaks window managers).
    public var enhancedUIBundleIDs: Set<String> = []
    public var settleMilliseconds: Int = 150
    public init() {}
}

public final class AppCompat: @unchecked Sendable {
    private let lock = NSLock()
    private var handled = Set<pid_t>()
    private var enabledAttributes: [pid_t: AXAttribute] = [:]
    private var readyAt: [pid_t: TimeInterval] = [:]
    private let readFlag: (pid_t, AXAttribute) -> Bool?
    private let setFlag: (pid_t, AXAttribute) -> AXError
    public var config = AppCompatConfig()
    public convenience init() {
        self.init(readFlag: { AXElement.application(pid: $0).bool($1) },
                  setFlag: { AXElement.application(pid: $0).set($1, bool: true) })
    }
    init(readFlag: @escaping (pid_t, AXAttribute) -> Bool?,
         setFlag: @escaping (pid_t, AXAttribute) -> AXError) {
        self.readFlag = readFlag; self.setFlag = setFlag
    }

    /// Detect without IPC: look for the Chromium/Electron framework inside the bundle.
    public static func isChromiumLike(bundleURL: URL?) -> Bool {
        guard let bundleURL else { return false }
        let fw = bundleURL.appendingPathComponent("Contents/Frameworks")
        for name in ["Electron Framework.framework", "Chromium Embedded Framework.framework", "Google Chrome Framework.framework",
                     "Microsoft Edge Framework.framework", "Brave Browser Framework.framework", "Arc Framework.framework", "Chromium Framework.framework"] {
            if FileManager.default.fileExists(atPath: fw.appendingPathComponent(name).path) { return true }
        }
        if let items = try? FileManager.default.contentsOfDirectory(atPath: fw.path) {
            return items.contains { $0.hasSuffix("Framework.framework") && ($0.contains("Chrom") || $0.contains("Electron")) }
        }
        return false
    }

    public enum Outcome: Sendable, Equatable { case alreadyHandled, notNeeded, setManual, setEnhanced }

    /// Chrome returns kAXErrorNotImplemented for AXEnhancedUserInterface writes it does honor, so read the flag back.
    private func enable(_ pid: pid_t, _ attribute: AXAttribute) -> Bool {
        setFlag(pid, attribute) == .success || readFlag(pid, attribute) == true
    }

    /// Call before scanning. Returns whether a settle-and-retry is warranted (true on first-time set).
    @discardableResult
    public func prepare(pid: pid_t, bundleID: String?, bundleURL: URL?, voiceOverRunning: Bool) -> Outcome {
        lock.lock(); defer { lock.unlock() }
        if handled.contains(pid) {
            // Other accessibility clients can disable the flag without restarting the browser.
            if let attribute = enabledAttributes[pid],
               (readyAt[pid] ?? 0) <= ProcessInfo.processInfo.systemUptime,
               readFlag(pid, attribute) == false {
                handled.remove(pid)
                enabledAttributes.removeValue(forKey: pid)
                readyAt.removeValue(forKey: pid)
            } else { return .alreadyHandled }
        }
        var outcome: Outcome = .notNeeded
        var attribute: AXAttribute?
        let chromium = Self.isChromiumLike(bundleURL: bundleURL)
        if chromium {
            if enable(pid, .manualAccessibility) {
                attribute = .manualAccessibility
                outcome = .setManual
            } else if !voiceOverRunning, enable(pid, .enhancedUserInterface) {
                attribute = .enhancedUserInterface
                outcome = .setEnhanced
            }
        }
        let enhanced = bundleID.map { config.enhancedUIBundleIDs.contains($0) } ?? false
        if enhanced, !voiceOverRunning, attribute != .enhancedUserInterface,
           enable(pid, .enhancedUserInterface) {
            attribute = .enhancedUserInterface
            outcome = .setEnhanced
        }
        if let attribute {
            handled.insert(pid)
            enabledAttributes[pid] = attribute
            let delay = outcome == .setEnhanced ? 2.3 : Double(max(0, config.settleMilliseconds)) / 1000
            readyAt[pid] = ProcessInfo.processInfo.systemUptime + delay
        } else if !chromium && !enhanced {
            handled.insert(pid)
        }
        // Failed writes and VoiceOver-owned activation must remain retryable.
        return outcome
    }

    /// Shared by warmup and scans: an already-handled process may still be settling.
    public func settleNanoseconds(pid: pid_t) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        return UInt64(max(0, (readyAt[pid] ?? 0) - ProcessInfo.processInfo.systemUptime) * 1_000_000_000)
    }

    public func forget(pid: pid_t) {
        lock.lock(); defer { lock.unlock() }
        handled.remove(pid); enabledAttributes.removeValue(forKey: pid); readyAt.removeValue(forKey: pid)
    }
    public func isHandled(pid: pid_t) -> Bool { lock.lock(); defer { lock.unlock() }; return handled.contains(pid) }
}
