// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Henrique Carvalho

@testable import BudsKit
import Testing

@Suite struct CaseOpenCheckTests {
    private func state(_ body: (inout BudsState) -> Void) -> BudsState {
        var s = BudsState()
        body(&s)
        return s
    }

    private func verdict(_ s: BudsState, name: String = "Redmi Buds 6 Pro", waited: Bool = false) -> CaseOpenCheck.Verdict {
        CaseOpenCheck.verdict(for: s, deviceName: name, waitedForWearStatus: waited)
    }

    @Test func wearStatusBitsDecodeEarAndCase() {
        var parser = FrameParser()
        var s = BudsSession()
        // Wear status 0x03: both earbuds in the case, neither in the ear.
        for frame in parser.feed([0xFE, 0xDC, 0xBA, 0x87, 0xF4, 0x00, 0x05, 0x02, 0x03, 0x00, 0x0C, 0x03, 0xEF]) {
            _ = s.handle(frame)
        }
        #expect(s.state.leftInCase == true && s.state.rightInCase == true)
        #expect(s.state.leftInEar == false && s.state.rightInEar == false)
    }

    /// Captured from a 5 Pro right after opening the case with both earbuds inside: device
    /// info (batteries E4 E4 DA, all charging), then the wear-status event 0x03 about 0.5 s later.
    @Test func redmiBuds5ProCaseOpened() {
        var parser = FrameParser()
        var s = BudsSession()
        let stream = """
        FE DC BA 04 02 00 38 00 02 11 00 52 65 64 6D 69 20 42 75 64 73 20 35 20 50 72 6F 05 01 43 77 43 77 02 02 E4 05 03 27 17 50 6D 02 04 00 02 05 00 03 06 43 77 02 08 01 04 07 E4 E4 DA 02 0D 01 EF
        """.split(separator: " ").map { UInt8($0, radix: 16)! }
        for frame in parser.feed(stream) { _ = s.handle(frame) }
        #expect(s.state.left == Battery(level: 100, charging: true))
        #expect(s.state.caseBattery == Battery(level: 90, charging: true))
        #expect(verdict(s.state, name: "Redmi Buds 5 Pro") == .wait)

        for frame in parser.feed([0xFE, 0xDC, 0xBA, 0xC7, 0xF4, 0x00, 0x05, 0x02, 0x03, 0x00, 0x0C, 0x03, 0xEF]) {
            _ = s.handle(frame)
        }
        #expect(s.state.leftInCase == true && s.state.rightInCase == true)
        #expect(verdict(s.state, name: "Redmi Buds 5 Pro") == .show)
    }

    @Test func wearStatusDecides() {
        #expect(verdict(state { $0.leftInCase = true; $0.rightInCase = false }) == .show)
        #expect(verdict(state { $0.leftInCase = false; $0.rightInCase = false; $0.leftInEar = true; $0.rightInEar = true }) == .skip)
        // One earbud already in the ear, the other still in the case.
        #expect(verdict(state { $0.leftInEar = true; $0.rightInCase = true }) == .show)
    }

    @Test func waitsForWearStatusBeforeGuessing() {
        let s = state { $0.left = Battery(level: 80, charging: true) }
        #expect(verdict(s) == .wait)
        #expect(verdict(s, waited: true) == .show)
    }

    @Test func fallsBackOnBatteries() {
        let inEar = state {
            $0.left = Battery(level: 90, charging: false)
            $0.right = Battery(level: 80, charging: false)
        }
        #expect(verdict(inEar, waited: true) == .skip)

        // Full earbuds in the case don't charge, but the 5 Pro and 6 Pro then report the case.
        var full = inEar
        full.caseBattery = Battery(level: 60, charging: false)
        #expect(verdict(full, waited: true) == .show)
        // The 4 Pro reports the case anytime, so that says nothing.
        #expect(verdict(full, name: "Redmi Buds 4 Pro", waited: true) == .skip)

        // Nothing reported at all: the link came up, so assume the case was opened.
        #expect(verdict(BudsState(), waited: true) == .show)
    }
}
