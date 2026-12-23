import AppKit
import XCTest
@testable import RME_Control

final class VolumeBarTests: XCTestCase {
    func testHoldAndDecay() {
        var meter = VolumeBarMeterChannel()
        meter.ingest(-7, now: 10, hold: 2)
        meter.ingest(-24, now: 10.2, hold: 2)
        XCTAssertEqual(meter.peak, -7)
        XCTAssertEqual(meter.level, -24)
        meter.ingest(-24, now: 12.5, hold: 2)
        XCTAssertEqual(meter.peak, -13)
    }

    func testClipLatchAndAutoClear() {
        var meter = VolumeBarMeterChannel()
        meter.ingest(0, now: 10, hold: 2)
        meter.ingest(-10, now: 11, hold: 2)
        XCTAssertTrue(meter.isClipped(now: 100, reset: 0))
        XCTAssertTrue(meter.isClipped(now: 12.9, reset: 3))
        XCTAssertFalse(meter.isClipped(now: 13, reset: 3))
        meter.resetClip()
        XCTAssertFalse(meter.isClipped(now: 11, reset: 0))
    }

    func testMissingSamplesAndDisabledHold() {
        var meter = VolumeBarMeterChannel()
        meter.ingest(-12, now: 1, hold: 0)
        meter.ingest(-25, now: 1.1, hold: 0)
        XCTAssertEqual(meter.peak, -25)
        meter.invalidateLive()
        meter.advance(now: 3, hold: 0)
        XCTAssertNil(meter.level)
        XCTAssertNil(meter.peak)
    }

    func testLiveMeterDoesNotHoldAndCapturesShortTransients() {
        var meter = VolumeBarMeterChannel()
        meter.ingest(-3, now: 10, hold: 2)
        meter.ingest(-30, now: 10.006, hold: 2)
        XCTAssertEqual(meter.consumeDisplayLevel(now: 10.016), -3)
        XCTAssertEqual(meter.consumeDisplayLevel(now: 10.032)!, -4.6, accuracy: 0.0001)
        XCTAssertEqual(meter.consumeDisplayLevel(now: 10.3), -30)
        XCTAssertEqual(meter.peak, -3)
        meter.ingest(-5, now: 10.4, hold: 2)
        meter.ingest(-40, now: 10.6, hold: 2)
        XCTAssertEqual(meter.consumeDisplayLevel(now: 10.61), -40)
        XCTAssertEqual(meter.consumeDisplayLevel(now: 12), -40)
        meter.invalidateLive()
        XCTAssertNil(meter.consumeDisplayLevel(now: 12.1))
    }

    func testSteadySignalRetainedUntilConnectionOrRouteReset() {
        var meter = VolumeBarMeterChannel()
        meter.ingest(-18, now: 1, hold: 2)
        meter.advance(now: 15, hold: 2)
        XCTAssertEqual(meter.consumeDisplayLevel(now: 15), -18)
        meter = VolumeBarMeterChannel()
        XCTAssertNil(meter.consumeDisplayLevel(now: 16))
        XCTAssertNil(meter.peak)
    }

    func testPeriodicSyncDeferralIsBounded() {
        var p = VolumeBarPreferences()
        XCTAssertFalse(p.shouldDeferPeriodicSync(widgetVisible: true, secondsSinceFullSync: 5))
        p.style = .widget
        XCTAssertTrue(p.shouldDeferPeriodicSync(widgetVisible: true, secondsSinceFullSync: 55))
        XCTAssertFalse(p.shouldDeferPeriodicSync(widgetVisible: true, secondsSinceFullSync: 60))
        XCTAssertFalse(p.shouldDeferPeriodicSync(widgetVisible: true, secondsSinceFullSync: .infinity))
        XCTAssertFalse(p.shouldDeferPeriodicSync(widgetVisible: false, secondsSinceFullSync: 5))
        p.showLiveMeters = false
        XCTAssertFalse(p.shouldDeferPeriodicSync(widgetVisible: true, secondsSinceFullSync: 5))
        p.showLiveMeters = true
        p.deferPeriodicMixerSync = false
        XCTAssertFalse(p.shouldDeferPeriodicSync(widgetVisible: true, secondsSinceFullSync: 5))
    }

    func testWidgetDoesNotRetargetToUnrelatedOutputFeedback() {
        let main = UUID(), phones = UUID()
        var p = VolumeBarPreferences()
        XCTAssertTrue(p.acceptsVolumeHUD(outputID: main, selectedOutputID: phones))
        p.style = .widget
        XCTAssertFalse(p.acceptsVolumeHUD(outputID: main, selectedOutputID: phones))
        XCTAssertTrue(p.acceptsVolumeHUD(outputID: phones, selectedOutputID: phones))
        XCTAssertFalse(p.acceptsVolumeHUD(outputID: phones, selectedOutputID: nil))
    }

    @MainActor func testIdleConnectionStatusProbeDoesNotSendFullState() {
        let f = MixerFixture()
        f.state.devicePresent = true
        var lastReceive = Date()
        var probes = 0
        let monitor = ConnectionMonitor(settings: f.settings, state: f.state,
            lastReceiveTime: { lastReceive }, onConnected: {},
            onIdle: { probes += 1; f.mixer.requestStatus() })
        monitor.update()
        XCTAssertTrue(f.state.isConnected)
        XCTAssertEqual(probes, 0)
        lastReceive = Date().addingTimeInterval(-2)
        monitor.update()
        XCTAssertTrue(f.state.isConnected)
        XCTAssertEqual(probes, 1)
        XCTAssertEqual(f.osc.last?.address, "/sendstate")
        lastReceive = Date().addingTimeInterval(-4)
        monitor.update()
        XCTAssertFalse(f.state.isConnected)
    }

    func testMeterSampleRate() {
        var meter = VolumeBarMeterChannel()
        for i in 0..<60 { meter.ingest(-20, now: Double(i)/60, hold: 2) }
        XCTAssertEqual(meter.samplesPerSecond(now: 0.99), 60)
        XCTAssertEqual(meter.samplesPerSecond(now: 2), 0)
    }

    func testOldPreferencesDecodeWithNewDefaults() throws {
        let data = Data(#"{"style":"widget","orientation":"horizontal","autoHideDelay":3,"peakHold":false}"#.utf8)
        let p = try JSONDecoder().decode(VolumeBarPreferences.self, from: data)
        XCTAssertEqual(p.style, .widget)
        XCTAssertEqual(p.orientation, .horizontal)
        XCTAssertEqual(p.autoHideDelay, 3)
        XCTAssertFalse(p.peakHold)
        XCTAssertTrue(p.showLiveMeters)
        XCTAssertEqual(p.backgroundOpacity, 1)
        XCTAssertEqual(p.frameKey, "horizontal")
        XCTAssertEqual(p.meterTheme, .hardwareLED)
        XCTAssertEqual(p.soloTheme, .segmentedHardware)
    }

    func testVolumeOnlyAndTransparencyRoundTrip() throws {
        var p = VolumeBarPreferences()
        p.orientation = .horizontal
        p.showLiveMeters = false
        p.backgroundTransparency = 0.65
        XCTAssertEqual(p.frameKey, "horizontal-volume-only")
        XCTAssertEqual(p.backgroundOpacity, 0.35, accuracy: 0.00001)
        let d = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(VolumeBarPreferences.self, from: d), p)
    }

    func testThemePreferencesRoundTrip() throws {
        for meterTheme in VolumeBarMeterTheme.allCases {
            for soloTheme in VolumeBarSoloTheme.allCases {
                var p = VolumeBarPreferences()
                p.meterTheme = meterTheme
                p.soloTheme = soloTheme
                p.orientation = .horizontal
                p.showLiveMeters = false
                XCTAssertEqual(try JSONDecoder().decode(VolumeBarPreferences.self, from: JSONEncoder().encode(p)), p)
                XCTAssertEqual(p.frameKey, "horizontal-volume-only")
            }
        }
    }

    func testUnknownThemeFallsBackWithoutLosingOtherPreferences() throws {
        let p = try JSONDecoder().decode(VolumeBarPreferences.self, from: Data(#"{"meterTheme":"future","soloTheme":"future","backgroundTransparency":0.5}"#.utf8))
        XCTAssertEqual(p.meterTheme, .hardwareLED)
        XCTAssertEqual(p.soloTheme, .segmentedHardware)
        XCTAssertEqual(p.backgroundOpacity, 0.5)
    }

    @MainActor func testSoloThemeSizes() {
        var p = VolumeBarPreferences()
        p.orientation = .horizontal
        p.showLiveMeters = false
        for theme in VolumeBarSoloTheme.allCases {
            p.soloTheme = theme
            XCTAssertEqual(VolumeBarWidget.baseSize(p).width, 205)
            XCTAssertEqual(VolumeBarWidget.baseSize(p).height, CGFloat(theme.height))
        }
        p.showLiveMeters = true
        XCTAssertEqual(VolumeBarWidget.baseSize(p).height, 104)
    }

    @MainActor func testSelectedOutputVolumeStepSendsExpectedOSCPayloadInBothModes() {
        let f = MixerFixture()
        let main = f.outputID(0)
        let phones = f.outputID(1)
        f.settings.volumeKeyOutputID = main
        f.settings.volumeBar.style = .widget
        f.mixer.stepVolume(outputID: f.settings.volumeKeyOutput!.id, byDB: 2)
        XCTAssertEqual(f.osc.last?.address, f.settings.outputs[0].oscAddress + "/faderlin")
        XCTAssertEqual(f.osc.last!.value, Float(f.state.output(main).value), accuracy: 0.0001)
        let mainValue = f.state.output(main).value

        f.settings.volumeKeyOutputID = phones
        f.mixer.stepVolume(outputID: f.settings.volumeKeyOutput!.id, byDB: -2)
        XCTAssertEqual(f.osc.last?.address, f.settings.outputs[1].oscAddress + "/faderlin")
        XCTAssertEqual(f.osc.last!.value, Float(f.state.output(phones).value), accuracy: 0.0001)
        XCTAssertEqual(f.state.output(main).value, mainValue)

        f.settings.volumeBar.style = .original
        f.mixer.stepVolume(outputID: f.settings.volumeKeyOutput!.id, byDB: 2)
        XCTAssertEqual(f.osc.last?.address, f.settings.outputs[1].oscAddress + "/faderlin")
        XCTAssertEqual(f.osc.last!.value, Float(f.state.output(phones).value), accuracy: 0.0001)
    }

    @MainActor func testAllMenuBarHUDsAvoidMenuBarWhenVisibleFrameIncludesIt() {
        let screen = NSRect(x: -1440, y: 200, width: 1440, height: 900)
        let alert = NSRect(x: -260, y: 1030, width: 220, height: 70)
        let placed = HudPresenter.menuBarHUDFrame(alert, screen: screen, visible: screen,
                                                  barHeight: 24, anchor: nil)
        XCTAssertEqual(placed.maxY, 1076)
        XCTAssertEqual(placed.minX, alert.minX)
        let visible = NSRect(x: -1440, y: 200, width: 1440, height: 864)
        let anchor = NSRect(x: -180, y: 1062, width: 24, height: 38)
        let anchored = HudPresenter.menuBarHUDFrame(alert, screen: screen, visible: visible,
                                                    barHeight: 24, anchor: anchor)
        XCTAssertEqual(anchored.maxY, 1062)
        let alreadyBelow = NSRect(x: -260, y: 800, width: 220, height: 70)
        XCTAssertEqual(HudPresenter.menuBarHUDFrame(alreadyBelow, screen: screen, visible: visible,
                                                    barHeight: 24, anchor: anchor), alreadyBelow)
    }

    @MainActor func testHUDPlacementWithHiddenBarAndForeignScreenAnchor() {
        let screen = NSRect(x: 0, y: -900, width: 1440, height: 900)
        let alert = NSRect(x: 1390, y: -15, width: 220, height: 70)
        // An anchor on another monitor must not pull this HUD off its screen.
        let foreign = NSRect(x: -120, y: 900, width: 24, height: 24)
        let placed = HudPresenter.menuBarHUDFrame(alert, screen: screen, visible: screen,
            barHeight: 38, anchor: foreign)
        XCTAssertEqual(placed.maxY, -38)
        XCTAssertEqual(placed.maxX, screen.maxX)
        XCTAssertGreaterThanOrEqual(placed.minY, screen.minY)
    }

    @MainActor func testPreferencesRoundTripAndOriginalDefault() {
        let t = TestStorage()
        let settings = AppSettings(storage: t.storage)
        XCTAssertEqual(settings.volumeBar.style, .original)
        settings.volumeBar.style = .widget
        settings.volumeBar.orientation = .horizontal
        settings.volumeBarFrames["horizontal"] = VolumeBarFrame(x: 50, y: 100, scale: 1.2)
        let loaded = AppSettings(storage: t.storage)
        XCTAssertEqual(loaded.volumeBar.style, .widget)
        XCTAssertEqual(loaded.volumeBar.orientation, .horizontal)
        XCTAssertEqual(loaded.volumeBarFrames["horizontal"]?.scale, 1.2)
    }
}
