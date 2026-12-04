// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Henrique Carvalho

import AppKit
import BudsKit
import Observation
import SwiftUI

/// Shows a battery card in the top-right corner of the screen when the case is opened with the
/// earbuds inside, the way macOS does for AirPods.
///
/// Opening the case powers the earbuds on and they connect to the Mac, so the trigger is a new
/// Bluetooth link (`linkUpCount`) followed by the control channel becoming ready. Once ready,
/// `CaseOpenCheck` looks at where the earbuds say they are and decides.
@MainActor
final class CasePopupController {
    static let enabledKey = "showCasePopup"

    private let controller: BudsController
    private let openMenu: () -> Void
    private var panel: NSPanel?
    private var seenLinkUps = 0
    /// Set while a link came up and the card hasn't been decided yet.
    private var pendingSince: Date?
    private var waitTask: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    private var hovering = false
    /// The wear-status grace period ran out without the earbuds saying where they are.
    private var waitedOut = false

    /// How long the card stays on screen (paused while the pointer is over it).
    private let visibleFor: Duration = .seconds(8)
    /// How long to wait for the earbuds to report where they are before deciding without it.
    private let wearStatusGrace: Duration = .seconds(2.5)
    /// A link that takes longer than this to become usable is no longer "the case was just opened".
    /// Generous on purpose: a 5 Pro was seen dropping its first link and the channel being
    /// refused once, ending up ready 39 s after the case was opened.
    private let pendingTimeout: TimeInterval = 60

    init(controller: BudsController, openMenu: @escaping () -> Void) {
        self.controller = controller
        self.openMenu = openMenu
        UserDefaults.standard.register(defaults: [Self.enabledKey: true])
        seenLinkUps = controller.linkUpCount
        observe()
    }

    private var enabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    private func observe() {
        withObservationTracking {
            _ = controller.linkUpCount
            _ = controller.connection
            _ = controller.state
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.evaluate()
                self?.observe()
            }
        }
    }

    private func evaluate() {
        if controller.linkUpCount != seenLinkUps {
            seenLinkUps = controller.linkUpCount
            finishPending()
            pendingSince = Date()
        }
        if controller.connection != .ready { dismiss() }
        guard let since = pendingSince else { return }
        guard Date().timeIntervalSince(since) < pendingTimeout else { return finishPending() }
        guard controller.connection == .ready else { return }

        switch CaseOpenCheck.verdict(for: controller.state, deviceName: controller.deviceName,
                                     waitedForWearStatus: waitedOut) {
        case .wait:
            guard waitTask == nil else { return }
            waitTask = Task { [weak self, wearStatusGrace] in
                try? await Task.sleep(for: wearStatusGrace)
                guard let self, !Task.isCancelled else { return }
                waitedOut = true
                evaluate()
            }
        case .show:
            finishPending()
            if enabled { show() }
        case .skip:
            finishPending()
        }
    }

    private func finishPending() {
        pendingSince = nil
        waitTask?.cancel()
        waitTask = nil
        waitedOut = false
    }

    // MARK: - Panel

    /// Shows the card now, whatever the earbuds' state (also used by the UI snapshot tool).
    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
                ?? NSScreen.main else { return }

        let size = panel.contentView?.fittingSize ?? NSSize(width: 320, height: 160)
        let margin: CGFloat = 12
        let visible = screen.visibleFrame
        let target = NSRect(x: visible.maxX - margin - size.width, y: visible.maxY - margin - size.height,
                            width: size.width, height: size.height)

        if !panel.isVisible {
            panel.setFrame(target.offsetBy(dx: 24, dy: 0), display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
        scheduleDismiss()
    }

    func dismiss() {
        dismissTask?.cancel()
        guard let panel, panel.isVisible else { return }
        let frame = panel.frame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(frame.offsetBy(dx: 24, dy: 0), display: true)
            panel.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                guard panel.alphaValue == 0 else { return }
                panel.orderOut(nil)
            }
        }
    }

    var panelWindow: NSWindow? { panel }

    private func scheduleDismiss() {
        dismissTask?.cancel()
        guard !hovering else { return }
        dismissTask = Task { [weak self, visibleFor] in
            try? await Task.sleep(for: visibleFor)
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false

        let card = CasePopupView(controller: controller) { [weak self] in
            self?.dismiss()
            self?.openMenu()
        } onClose: { [weak self] in
            self?.dismiss()
        } onHover: { [weak self] inside in
            guard let self else { return }
            hovering = inside
            if inside { dismissTask?.cancel() } else { scheduleDismiss() }
        }
        let hosting = NSHostingView(rootView: card)
        hosting.sizingOptions = [.intrinsicContentSize]

        // Behind-window blur with rounded corners, like a notification banner.
        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = Self.roundedMask(radius: CasePopupView.cornerRadius)
        background.addSubview(hosting)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: background.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        panel.contentView = background
        return panel
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

struct CasePopupView: View {
    static let cornerRadius: CGFloat = 18

    let controller: BudsController
    let onOpen: () -> Void
    let onClose: () -> Void
    let onHover: (Bool) -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "earbuds.case.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(controller.deviceName ?? "Redmi Buds").font(.headline)
                    Text(controller.connection.label).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("popup.close"))
                .opacity(hovering ? 1 : 0)
            }
            BatteryRow(state: controller.state, lastCase: controller.lastCaseBattery)
        }
        .padding(16)
        .frame(width: 300)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.15)) { hovering = inside }
            onHover(inside)
        }
    }
}
