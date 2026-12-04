// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Henrique Carvalho

import Foundation

/// Right after the earbuds connect, decides whether they did so because the case was opened
/// with them inside: the moment macOS shows its battery card for AirPods.
public enum CaseOpenCheck {
    public enum Verdict: Equatable, Sendable {
        /// Not enough information yet; ask again once more state arrives or the grace period ends.
        case wait
        case show
        case skip
    }

    /// - Parameter waitedForWearStatus: the earbuds had their chance to report where they are.
    public static func verdict(for state: BudsState, deviceName: String?, waitedForWearStatus: Bool) -> Verdict {
        // The wear status says it directly.
        if state.leftInCase == true || state.rightInCase == true { return .show }
        let wearKnown = [state.leftInCase, state.rightInCase, state.leftInEar, state.rightInEar].contains { $0 != nil }
        if wearKnown { return .skip }
        guard waitedForWearStatus else { return .wait }

        // No wear status: fall back on the batteries. An earbud that is charging sits in the
        // case, and most models only report the case while an earbud is in it.
        guard state.left != nil || state.right != nil || state.caseBattery != nil else { return .show }
        if state.left?.charging == true || state.right?.charging == true { return .show }
        if state.caseBattery != nil, !reportsCaseBatteryAnytime(deviceName: deviceName) { return .show }
        return .skip
    }

    /// The 4 Pro reports the case battery even with both earbuds in the ear, so for it a case
    /// reading says nothing about where the earbuds are.
    static func reportsCaseBatteryAnytime(deviceName: String?) -> Bool {
        (deviceName?.lowercased() ?? "").contains("redmi buds 4 pro")
    }
}
