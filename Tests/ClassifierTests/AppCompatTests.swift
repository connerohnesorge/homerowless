import XCTest
import ApplicationServices
import AXCore
@testable import Discovery

final class AppCompatTests: XCTestCase {
    func testFailedActivationIsRetriedAndSettlingIsShared() {
        var result = AXError.cannotComplete
        var writes = 0
        let compat = AppCompat(readFlag: { _, _ in false }, setFlag: { _, _ in
            writes += 1
            return result
        })
        compat.config.enhancedUIBundleIDs = ["test.browser"]
        func prepare() -> AppCompat.Outcome {
            compat.prepare(pid: 123, bundleID: "test.browser", bundleURL: nil, voiceOverRunning: false)
        }
        XCTAssertEqual(prepare(), .notNeeded)
        XCTAssertFalse(compat.isHandled(pid: 123))
        XCTAssertEqual(compat.settleNanoseconds(pid: 123), 0)
        result = .success
        XCTAssertEqual(prepare(), .setEnhanced)
        XCTAssertEqual(writes, 2)
        XCTAssertGreaterThan(compat.settleNanoseconds(pid: 123), 2_000_000_000)
        XCTAssertEqual(prepare(), .alreadyHandled)
        XCTAssertEqual(writes, 2, "Do not restart Chrome's debounce while activation is pending")
        XCTAssertGreaterThan(compat.settleNanoseconds(pid: 123), 0)
        compat.forget(pid: 123)
        XCTAssertFalse(compat.isHandled(pid: 123))
        XCTAssertEqual(compat.settleNanoseconds(pid: 123), 0)
    }

    func testDisabledFlagIsReapplied() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents/Frameworks/Electron Framework.framework"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        var enabled = true
        var writes = 0
        let compat = AppCompat(readFlag: { _, _ in enabled }, setFlag: { _, attribute in
            XCTAssertEqual(attribute, .manualAccessibility)
            writes += 1
            return .success
        })
        compat.config.settleMilliseconds = 0
        func prepare() -> AppCompat.Outcome {
            compat.prepare(pid: 123, bundleID: nil, bundleURL: bundle, voiceOverRunning: false)
        }
        XCTAssertEqual(prepare(), .setManual)
        XCTAssertEqual(prepare(), .alreadyHandled)
        enabled = false
        XCTAssertEqual(prepare(), .setManual)
        XCTAssertEqual(writes, 2)
    }

    func testVoiceOverDoesNotPermanentlySuppressActivation() {
        var writes = 0
        let compat = AppCompat(readFlag: { _, _ in nil }, setFlag: { _, _ in
            writes += 1
            return .success
        })
        compat.config.enhancedUIBundleIDs = ["test.browser"]
        XCTAssertEqual(compat.prepare(pid: 123, bundleID: "test.browser", bundleURL: nil, voiceOverRunning: true), .notNeeded)
        XCTAssertEqual(writes, 0)
        XCTAssertFalse(compat.isHandled(pid: 123))
        XCTAssertEqual(compat.prepare(pid: 123, bundleID: "test.browser", bundleURL: nil, voiceOverRunning: false), .setEnhanced)
        XCTAssertEqual(writes, 1)
    }

    func testChromeHonoredWriteThatReportsNotImplementedIsTracked() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents/Frameworks/Google Chrome Framework.framework"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        // Observed from Chrome: AXManualAccessibility -> -25205, AXEnhancedUserInterface write -> -25208 yet the flag reads back true.
        var enhanced = false
        var enhancedWrites = 0
        let compat = AppCompat(readFlag: { _, attribute in attribute == .enhancedUserInterface ? enhanced : nil },
                               setFlag: { _, attribute in
            guard attribute == .enhancedUserInterface else { return .attributeUnsupported }
            enhancedWrites += 1
            enhanced = true
            return .notImplemented
        })
        func prepare() -> AppCompat.Outcome {
            compat.prepare(pid: 123, bundleID: "com.google.Chrome", bundleURL: bundle, voiceOverRunning: false)
        }
        XCTAssertEqual(prepare(), .setEnhanced)
        XCTAssertTrue(compat.isHandled(pid: 123))
        XCTAssertGreaterThan(compat.settleNanoseconds(pid: 123), 2_000_000_000)
        XCTAssertEqual(prepare(), .alreadyHandled)
        XCTAssertEqual(enhancedWrites, 1)
    }
}
