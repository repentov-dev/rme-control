import AppKit
import SwiftUI

/// A detached, non-activating HUD. The original popover still handles legacy mode.
@MainActor final class VolumeBarController {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let settings: AppSettings
    private let viewModel: MixerViewModel
    private let display = VolumeBarDisplay()
    private var panel: Panel?
    private var orientation: VolumeBarOrientation?
    private var target: UUID?
    private var route: [String?] = [nil, nil]
    private var channels = [VolumeBarMeterChannel(), VolumeBarMeterChannel()]
    private var timer: Timer?
    private var frameTiming = VolumeBarGapMonitor()
    private var lastPeriodicSync: Double?
    private var hideTimer: Timer?
    private var fadeTimer: Timer?
    private var interaction = false
    private var lastConfig: VolumeBarPreferences

    init(settings: AppSettings, viewModel: MixerViewModel) {
        self.settings = settings
        self.viewModel = viewModel
        lastConfig = settings.volumeBar
    }

    func start() {
        target = settings.volumeKeyOutput?.id
        lastPeriodicSync = now
        updateRoute()
        observe({ [weak self] in self?.viewModel.isConnected ?? false }) { [weak self] connected in
            guard let self, !connected else { return }
            // Clear stale readings even when the panel is hidden. The next
            // connection starts with fresh samples for the selected route.
            self.channels = [VolumeBarMeterChannel(), VolumeBarMeterChannel()]
            self.display.meters.readings = [VolumeBarReading(), VolumeBarReading()]
        }
        observe({ [weak self] in self?.settings.volumeBar }) { [weak self] config in
            if let config { self?.configurationChanged(config) }
        }
        observe({ [weak self] in self?.settings.volumeKeyOutput?.id }) { [weak self] id in
            self?.setTarget(id)
        }
        // Routing edits can change an OSC address without changing the channel ID.
        observe({ [weak self] in self?.settings.outputs }) { [weak self] _ in self?.updateRoute() }
        observe({ [weak self] in self?.settings.inputs }) { [weak self] _ in self?.updateRoute() }
    }

    func stop() {
        display.previewing = false
        hide(force: true)
        panel?.close()
        panel = nil
    }

    private var config: VolumeBarPreferences { settings.volumeBar }
    var isEnabled: Bool { config.style == .widget }
    var shouldDeferPeriodicSync: Bool {
        config.shouldDeferPeriodicSync(widgetVisible: panel?.isVisible == true,
                                       secondsSinceFullSync: lastPeriodicSync.map { now - $0 } ?? .infinity)
    }
    func notePeriodicSync() { lastPeriodicSync = now }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func configurationChanged(_ next: VolumeBarPreferences) {
        let previous = lastConfig
        lastConfig = next
        guard next.style == .widget else {
            display.previewing = false
            hide(force: true)
            panel?.close()
            panel = nil
            return
        }
        if next.meterSource != previous.meterSource || next.leftInputID != previous.leftInputID || next.rightInputID != previous.rightInputID {
            updateRoute()
        }
        if !next.showClipping || !previous.showClipping { resetClip() }
        let visible = panel?.isVisible == true
        if previous.showLiveMeters != next.showLiveMeters {
            channels = [VolumeBarMeterChannel(), VolumeBarMeterChannel()]
            display.meters.readings = [VolumeBarReading(), VolumeBarReading()]
        }
        if previous.orientation != next.orientation || previous.showLiveMeters != next.showLiveMeters {
            hide(force: true)
            panel?.close()
            panel = nil
        }
        if let panel {
            let oldBase = VolumeBarWidget.baseSize(previous)
            let newBase = VolumeBarWidget.baseSize(next)
            if oldBase != newBase {
                // Horizontal solo themes have different heights. Keep the
                // existing width/scale and top-left anchor when switching.
                let oldFrame = panel.frame
                let scale = oldFrame.width / oldBase.width
                let size = NSSize(width: newBase.width * scale, height: newBase.height * scale)
                panel.setFrame(constrained(NSRect(x: oldFrame.minX, y: oldFrame.maxY - size.height,
                                                  width: size.width, height: size.height)), display: true)
                let rect = panel.frame
                settings.volumeBarFrames[next.frameKey] = VolumeBarFrame(x: rect.minX, y: rect.minY, scale: rect.width / newBase.width)
            }
            refreshContent()
        }
        if visible || next.alwaysVisible || display.previewing { showSelectedOutput() }
    }

    private func setTarget(_ id: UUID?) {
        guard target != id else { return }
        endFaderEdit()
        target = id
        channels = [VolumeBarMeterChannel(), VolumeBarMeterChannel()]
        display.meters.readings = [VolumeBarReading(), VolumeBarReading()]
        updateRoute()
        // The hosting view retains its old output ID while the panel is hidden.
        // Refresh it on every target change, not just when the panel is visible.
        refreshContent()
    }

    private func updateRoute() {
        let next: [String?]
        if config.meterSource == .input {
            let left = config.leftInputID.flatMap { settings.input(id: $0)?.resolvedLevelAddress }
            let right = config.rightInputID.flatMap { settings.input(id: $0)?.resolvedLevelAddress }
            next = [left, right]
        } else if let output = target.flatMap({ settings.output(id: $0) }) {
            let right = output.resolvedPartnerAddress.map { OSCAddress.levelAddress(forChannelAddress: $0, prefix: OSCAddress.levelOutputPrefix) }
            next = [output.resolvedLevelAddress, right]
        } else { next = [nil, nil] }
        if next != route {
            route = next
            channels = [VolumeBarMeterChannel(), VolumeBarMeterChannel()]
            display.meters.readings = [VolumeBarReading(), VolumeBarReading()]
        }
    }

    /// Receive raw meter samples from the existing OSC client, including the
    /// stereo partner even if it has no separately configured mixer row.
    func receiveLevel(address: String, value: Float) {
        guard route.contains(address), config.style == .widget, config.showLiveMeters else { return }
        let t = now
        for index in route.indices where route[index] == address {
            channels[index].ingest(Double(value), now: t, hold: config.holdDuration)
        }
    }

    func meterStatus() -> String {
        let t = now
        let updateStatus = route.indices.map { index in
            let label = index == 0 ? "L" : "R"
            guard let address = route[index] else { return "\(label): not configured" }
            let rate = channels[index].samplesPerSecond(now: t)
            let age = channels[index].lastSample.map { String(format: "%.0f ms ago", max(0, t - $0) * 1000) } ?? "no samples"
            return "\(label): \(rate) samples/s, \(age), gap \(channels[index].timing.status(now: t)) (\(address))"
        }.joined(separator: "\n")
        let renderStatus = timer == nil ? "Widget hidden" : "Display frame gap: \(frameTiming.status(now: t))"
        let syncAge = lastPeriodicSync.map { String(format: "%.1f s ago", max(0, t - $0)) } ?? "none"
        let syncStatus = shouldDeferPeriodicSync ? "Periodic full sync deferred (up to 60 s)" : "Periodic full sync active"
        return updateStatus + "\n" + renderStatus + "\n" + syncStatus + " (last sent: " + syncAge + ")"
    }

    func showSelectedOutput() {
        show(outputID: settings.volumeKeyOutput?.id)
    }

    func show(outputID: UUID?) {
        // OSC may report changes for other outputs, especially immediately
        // after switching. Never let these retarget the selected-output widget.
        guard config.style == .widget, outputID == settings.volumeKeyOutput?.id else { return }
        setTarget(outputID)
        if panel == nil || orientation != config.orientation { makePanel() }
        guard let panel else { return }
        fadeTimer?.invalidate()
        fadeTimer = nil
        panel.alphaValue = 1
        // Do not order the panel to the front repeatedly while its fader is being dragged.
        if !panel.isVisible {
            panel.setFrame(constrained(panel.frame), display: true)
            panel.orderFrontRegardless()
        }
        tick()
        startMeterTimer()
        scheduleHide()
    }

    func hideTransient() {
        guard !display.previewing, !config.alwaysVisible, !interaction else { return }
        hide(force: false)
    }

    func preview() {
        guard config.style == .widget else { return }
        display.previewing = true
        show(outputID: settings.volumeKeyOutput?.id)
    }

    func finishPreview() {
        display.previewing = false
        scheduleHide()
    }

    func resetLayout() {
        let key = config.frameKey
        settings.volumeBarFrames.removeValue(forKey: key)
        if let panel {
            panel.setFrame(defaultFrame(), display: true)
        }
        preview()
    }

    private func makePanel() {
        panel?.close()
        let orientation = config.orientation
        self.orientation = orientation
        let frame = restoredFrame()
        let panel = Panel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        self.panel = panel
        refreshContent()
        panel.setFrame(frame, display: true)
    }

    private func refreshContent() {
        guard let panel else { return }
        let root = VolumeBarWidget(viewModel: viewModel, outputID: target, preferences: config, display: display,
                                   onInteraction: { [weak self] in self?.setInteraction($0) },
                                   onFinishPreview: { [weak self] in self?.finishPreview() },
                                   onResetClip: { [weak self] in self?.resetClip() },
                                   onResize: { [weak self] in self?.resize(delta: $0, initial: $1, ended: $2) },
                                   onMove: { [weak self] in self?.move(delta: $0, initial: $1, ended: $2) })
        // Update an existing host instead of replacing it during a drag.
        if let hosting = panel.contentView as? FirstMouseHostingView<VolumeBarWidget> {
            hosting.rootView = root
        } else {
            let hosting = FirstMouseHostingView(rootView: root)
            hosting.sizingOptions = []
            hosting.frame = NSRect(origin: .zero, size: panel.frame.size)
            hosting.autoresizingMask = [.width, .height]
            panel.contentView = hosting
        }
    }

    private func tick() {
        guard config.showLiveMeters else { return }
        let t = now
        let connected = viewModel.isConnected
        // TotalMix may send only changed levels. Sample age is diagnostic,
        // not a reliable sign of disconnection. Reset on connection loss or
        // route change instead of blanking a steady signal after three seconds.
        for index in channels.indices {
            channels[index].advance(now: t, hold: config.holdDuration)
        }
        let next = channels.indices.map { index in
            let live = channels[index].consumeDisplayLevel(now: t)
            return VolumeBarReading(level: connected ? live : nil,
                                    peak: connected ? channels[index].peak : nil,
                                    clipped: connected && config.showClipping && channels[index].isClipped(now: t, reset: config.clipResetSeconds))
        }
        if display.meters.readings != next { display.meters.readings = next }
    }

    private func startMeterTimer() {
        guard config.showLiveMeters, timer == nil else { return }
        // Use the screen's native refresh cadence (up to 120 Hz).
        let fps = min(120, max(60, NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60))
        frameTiming = VolumeBarGapMonitor()
        let timer = Timer(timeInterval: 1.0 / Double(fps), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.frameTiming.record(now: self.now)
                self.tick()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func resetClip() {
        for index in channels.indices { channels[index].resetClip() }
        tick()
    }

    private func scheduleHide() {
        hideTimer?.invalidate()
        hideTimer = nil
        guard panel?.isVisible == true, !interaction, !display.previewing, !config.alwaysVisible else { return }
        let timer = Timer(timeInterval: config.hideDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.beginFade() }
        }
        hideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func beginFade() {
        guard !interaction, !display.previewing, !config.alwaysVisible, let panel else { return }
        fadeTimer?.invalidate()
        let start = now
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                let fraction = min(1, (self.now - start) / 0.18)
                panel.alphaValue = 1 - CGFloat(fraction)
                if fraction >= 1 { self.hide(force: false) }
            }
        }
        fadeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func hide(force: Bool) {
        if !force && (interaction || display.previewing || config.alwaysVisible) { return }
        if force { endFaderEdit() }
        hideTimer?.invalidate(); hideTimer = nil
        fadeTimer?.invalidate(); fadeTimer = nil
        timer?.invalidate(); timer = nil
        panel?.orderOut(nil)
        panel?.alphaValue = 1
        interaction = false
    }

    private func endFaderEdit() {
        guard let id = display.editingOutputID else { return }
        display.editingOutputID = nil
        viewModel.setDragInProgress(false)
        if viewModel.isConnected { viewModel.sendVolume(viewModel.outputValue(id), for: id) }
        setInteraction(false)
    }

    private func setInteraction(_ active: Bool) {
        interaction = active
        if active {
            hideTimer?.invalidate(); hideTimer = nil
            fadeTimer?.invalidate(); fadeTimer = nil
            panel?.alphaValue = 1
        } else { scheduleHide() }
    }

    private func move(delta: NSPoint, initial: NSRect, ended: Bool) {
        guard let panel else { return }
        setInteraction(true)
        panel.setFrameOrigin(NSPoint(x: initial.minX + delta.x, y: initial.minY + delta.y))
        if ended { finishLayoutChange() }
    }

    private func resize(delta: NSPoint, initial: NSRect, ended: Bool) {
        guard let panel else { return }
        setInteraction(true)
        let base = VolumeBarWidget.baseSize(config)
        let initialScale = initial.width / base.width
        let change = (delta.x * base.width - delta.y * base.height) / (base.width * base.width + base.height * base.height)
        let scale = min(max(initialScale + change, 0.65), 2.5)
        let size = NSSize(width: base.width * scale, height: base.height * scale)
        panel.setFrame(NSRect(x: initial.minX, y: initial.maxY - size.height, width: size.width, height: size.height), display: true)
        if ended { finishLayoutChange() }
    }

    private func finishLayoutChange() {
        if let panel {
            panel.setFrame(constrained(panel.frame), display: true)
            let rect = panel.frame
            settings.volumeBarFrames[config.frameKey] = VolumeBarFrame(x: rect.minX, y: rect.minY,
                scale: rect.width / VolumeBarWidget.baseSize(config).width)
        }
        setInteraction(false)
    }

    private func defaultFrame() -> NSRect {
        let base = VolumeBarWidget.baseSize(config)
        let bounds = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return constrained(NSRect(x: bounds.maxX - base.width - 24, y: bounds.midY - base.height / 2, width: base.width, height: base.height))
    }

    private func restoredFrame() -> NSRect {
        guard let save = settings.volumeBarFrames[config.frameKey],
              save.x.isFinite, save.y.isFinite, save.scale.isFinite else { return defaultFrame() }
        let base = VolumeBarWidget.baseSize(config)
        let scale = min(max(save.scale, 0.65), 2.5)
        return constrained(NSRect(x: save.x, y: save.y, width: base.width * scale, height: base.height * scale))
    }

    private func constrained(_ rect: NSRect) -> NSRect {
        guard let screen = NSScreen.screens.max(by: {
            let a = $0.visibleFrame.intersection(rect), b = $1.visibleFrame.intersection(rect)
            return a.width * a.height < b.width * b.height
        }), rect.width > 0, rect.height > 0 else { return rect }
        let bounds = screen.visibleFrame.intersects(rect) ? screen.visibleFrame : (NSScreen.main?.visibleFrame ?? screen.visibleFrame)
        let ratio = min(1, bounds.width / rect.width, bounds.height / rect.height)
        let width = rect.width * ratio, height = rect.height * ratio
        return NSRect(x: min(max(rect.minX, bounds.minX), bounds.maxX - width),
                      y: min(max(rect.minY, bounds.minY), bounds.maxY - height),
                      width: width, height: height)
    }
}
