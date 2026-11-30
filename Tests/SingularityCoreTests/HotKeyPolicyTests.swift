import Testing
@testable import SingularityCore

/// When the global capture hotkey may be registered (spec "Capture" → "The hotkey").
@Suite struct HotKeyPolicyTests {
    @Test func testCopyNeverRegisters() {
        #expect(!HotKeyPolicy.mayRegister(environment: ["SINGULARITY_HOME": "/private/tmp/sg-x"], isBundle: true))
        // Only exactly "1" opens it: anything else is still a test copy.
        #expect(!HotKeyPolicy.mayRegister(environment: ["SINGULARITY_HOME": "/private/tmp/sg-x",
                                                        "SINGULARITY_REAL_HOTKEY": "yes"], isBundle: true))
        #expect(!HotKeyPolicy.mayRegister(environment: ["SINGULARITY_HOME": "/private/tmp/sg-x",
                                                        "SINGULARITY_REAL_HOTKEY": "0"], isBundle: true))
        // The real copy (no SINGULARITY_HOME) in a bundle does.
        #expect(HotKeyPolicy.mayRegister(environment: [:], isBundle: true))
    }

    @Test func realHotkeySwitchAllows() {
        #expect(HotKeyPolicy.mayRegister(environment: ["SINGULARITY_HOME": "/private/tmp/sg-x",
                                                       "SINGULARITY_REAL_HOTKEY": "1"], isBundle: true))
    }

    @Test func bareBinaryNeverRegisters() {
        #expect(!HotKeyPolicy.mayRegister(environment: [:], isBundle: false))
        // The switch never opens it for a bare binary (swift test, a debug binary).
        #expect(!HotKeyPolicy.mayRegister(environment: ["SINGULARITY_REAL_HOTKEY": "1"], isBundle: false))
        #expect(!HotKeyPolicy.mayRegister(environment: ["SINGULARITY_HOME": "/private/tmp/sg-x",
                                                        "SINGULARITY_REAL_HOTKEY": "1"], isBundle: false))
    }
}
