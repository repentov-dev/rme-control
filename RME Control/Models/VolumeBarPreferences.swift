import Foundation

enum VolumeBarStyle: String, Codable, CaseIterable { case original, widget }
enum VolumeBarOrientation: String, Codable, CaseIterable { case vertical, horizontal }
enum VolumeBarMeterSource: String, Codable, CaseIterable { case output, input }

enum VolumeBarMeterTheme: String, Codable, CaseIterable {
    case studioClassic, modernMacOS, neonStudio, hardwareLED

    var title: String {
        switch self {
        case .studioClassic: "Studio Classic"
        case .modernMacOS: "Modern macOS"
        case .neonStudio: "Neon Studio"
        case .hardwareLED: "Hardware LED"
        }
    }
}

enum VolumeBarSoloTheme: String, Codable, CaseIterable {
    case macOSGlass, studioBlue, ultraMinimal, segmentedHardware

    var title: String {
        switch self {
        case .macOSGlass: "macOS Glass"
        case .studioBlue: "Studio Blue"
        case .ultraMinimal: "Ultra-Minimal"
        case .segmentedHardware: "Segmented Hardware Meter"
        }
    }

    var height: Double {
        switch self {
        case .macOSGlass: 40
        case .studioBlue: 48
        case .ultraMinimal: 22
        case .segmentedHardware: 48
        }
    }
}

struct VolumeBarPreferences: Codable, Equatable {
    var style: VolumeBarStyle = .original
    var orientation: VolumeBarOrientation = .vertical
    var alwaysVisible = false
    var autoHideDelay = 1.5
    var peakHold = true
    var peakHoldDuration = 2.0
    var showClipping = true
    /// Zero means latched until clicked.
    var clipResetSeconds = 0.0
    var meterSource: VolumeBarMeterSource = .output
    var leftInputID: UUID?
    var rightInputID: UUID?
    var showLiveMeters = true
    var meterTheme: VolumeBarMeterTheme = .hardwareLED
    var soloTheme: VolumeBarSoloTheme = .segmentedHardware
    var deferPeriodicMixerSync = true
    /// 0 is fully opaque and 1 is fully transparent. Only the panel background fades.
    var backgroundTransparency = 0.0

    private enum CodingKeys: String, CodingKey {
        case style, orientation, alwaysVisible, autoHideDelay, peakHold, peakHoldDuration
        case showClipping, clipResetSeconds, meterSource, leftInputID, rightInputID
        case showLiveMeters, backgroundTransparency, deferPeriodicMixerSync, meterTheme, soloTheme
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        style = try c.decodeIfPresent(VolumeBarStyle.self, forKey: .style) ?? .original
        orientation = try c.decodeIfPresent(VolumeBarOrientation.self, forKey: .orientation) ?? .vertical
        alwaysVisible = try c.decodeIfPresent(Bool.self, forKey: .alwaysVisible) ?? false
        autoHideDelay = try c.decodeIfPresent(Double.self, forKey: .autoHideDelay) ?? 1.5
        peakHold = try c.decodeIfPresent(Bool.self, forKey: .peakHold) ?? true
        peakHoldDuration = try c.decodeIfPresent(Double.self, forKey: .peakHoldDuration) ?? 2
        showClipping = try c.decodeIfPresent(Bool.self, forKey: .showClipping) ?? true
        clipResetSeconds = try c.decodeIfPresent(Double.self, forKey: .clipResetSeconds) ?? 0
        meterSource = try c.decodeIfPresent(VolumeBarMeterSource.self, forKey: .meterSource) ?? .output
        leftInputID = try c.decodeIfPresent(UUID.self, forKey: .leftInputID)
        rightInputID = try c.decodeIfPresent(UUID.self, forKey: .rightInputID)
        showLiveMeters = try c.decodeIfPresent(Bool.self, forKey: .showLiveMeters) ?? true
        meterTheme = (try? c.decode(VolumeBarMeterTheme.self, forKey: .meterTheme)) ?? .hardwareLED
        soloTheme = (try? c.decode(VolumeBarSoloTheme.self, forKey: .soloTheme)) ?? .segmentedHardware
        deferPeriodicMixerSync = try c.decodeIfPresent(Bool.self, forKey: .deferPeriodicMixerSync) ?? true
        backgroundTransparency = try c.decodeIfPresent(Double.self, forKey: .backgroundTransparency) ?? 0
    }

    var backgroundOpacity: Double {
        1 - min(max(backgroundTransparency.isFinite ? backgroundTransparency : 0, 0), 1)
    }

    var frameKey: String {
        showLiveMeters ? orientation.rawValue : orientation.rawValue + "-volume-only"
    }

    /// Keep frequent full-state requests out of the live rendering path, but
    /// bound the delay so missed UDP control feedback is eventually reconciled.
    static let maximumSyncDeferral: TimeInterval = 60

    func shouldDeferPeriodicSync(widgetVisible: Bool, secondsSinceFullSync: TimeInterval) -> Bool {
        style == .widget && showLiveMeters && deferPeriodicMixerSync && widgetVisible
            && secondsSinceFullSync >= 0 && secondsSinceFullSync < Self.maximumSyncDeferral
    }

    /// The floating fader deliberately follows the keyboard-selected output.
    /// Unrelated OSC feedback must not change the channel the user can adjust.
    func acceptsVolumeHUD(outputID: UUID, selectedOutputID: UUID?) -> Bool {
        style == .original || outputID == selectedOutputID
    }

    var hideDelay: Double { min(max(autoHideDelay.isFinite ? autoHideDelay : 1.5, 0.5), 10) }
    var holdDuration: Double { peakHold ? min(max(peakHoldDuration.isFinite ? peakHoldDuration : 2, 0.1), 10) : 0 }
}

struct VolumeBarFrame: Codable, Equatable {
    var x: Double
    var y: Double
    var scale: Double
}

/// Measure meaningful pauses without retaining every frame/sample. Diagnostics
/// report the worst interval of at least 50ms in the most recent 10 seconds.
struct VolumeBarGapMonitor {
    private var previous: Double?
    private var gaps: [(at: Double, duration: Double)] = []

    mutating func record(now: Double) {
        defer { previous = now }
        guard let previous, now >= previous else { return }
        let gap = now - previous
        guard gap >= 0.05 else { return }
        gaps.removeAll { now - $0.at > 10 }
        gaps.append((at: now, duration: gap))
        if gaps.count > 201 { gaps.removeFirst(gaps.count - 201) }
    }

    func worstRecentGap(now: Double) -> Double? {
        gaps.lazy.filter { now - $0.at <= 10 && now >= $0.at }.map(\.duration).max()
    }

    func status(now: Double) -> String {
        guard previous != nil else { return "no updates" }
        let worst = max(worstRecentGap(now: now) ?? 0, max(0, now - (previous ?? now)))
        return worst >= 0.05 ? String(format: "%.0f ms", worst * 1000) : "< 50 ms"
    }
}

/// One channel of reported OSC levels, captured before UI throttling.
struct VolumeBarMeterChannel {
    private(set) var level: Double?
    private(set) var peak: Double?
    private(set) var lastSample: Double?
    private var holdUntil = 0.0
    private var lastTick: Double?
    private var clippedAt: Double?
    private var framePeak: Double?
    private var framePeakAt = 0.0
    private var sampleTimes: [Double] = []
    private(set) var timing = VolumeBarGapMonitor()
    private var displayedLevel: Double?
    private var displayTime: Double?

    /// Treat an unchanged channel as unchanged, not silent. TotalMix need not
    /// transmit every channel in every OSC update. The controller expires the
    /// entire selected meter stream when it stops receiving data.

    /// Preserve short transients between display refreshes without holding the live bar.
    mutating func consumeDisplayLevel(now: Double) -> Double? {
        let elapsed = max(0, now - (displayTime ?? now))
        displayTime = now
        defer { framePeak = nil }
        guard let level else { displayedLevel = nil; return nil }
        let target = framePeak.map { now - framePeakAt <= 0.05 ? max($0, level) : level } ?? level
        // Immediate attack; a fast, time-based release toward the latest
        // measured level, not a fabricated intermediate input sample.
        if let previous = displayedLevel, previous > target {
            displayedLevel = max(target, previous - elapsed * 100)
        } else {
            displayedLevel = target
        }
        return displayedLevel
    }

    mutating func invalidateLive() {
        level = nil
        framePeak = nil
        displayedLevel = nil
        displayTime = nil
    }

    func samplesPerSecond(now: Double) -> Int {
        sampleTimes.reduce(0) { $0 + (now - $1 < 1 && now >= $1 ? 1 : 0) }
    }

    mutating func ingest(_ sample: Double, now: Double, hold: Double) {
        guard sample.isFinite || sample == -.infinity else { return }
        advance(now: now, hold: hold)
        level = max(-100, min(0, sample))
        lastSample = now
        timing.record(now: now)
        if let level, framePeak == nil || now - framePeakAt > 0.05 || level >= framePeak! {
            framePeak = level
            framePeakAt = now
        }
        // Bound diagnostic history to one second (and a defensive maximum).
        sampleTimes.append(now)
        if let first = sampleTimes.firstIndex(where: { now - $0 < 1 }) {
            if first > 0 { sampleTimes.removeFirst(first) }
        }
        if sampleTimes.count > 512 { sampleTimes.removeFirst(sampleTimes.count - 512) }
        if hold == 0 || peak == nil || level! >= peak! {
            peak = level
            holdUntil = now + hold
        }
        if sample >= 0 { clippedAt = now }
    }

    mutating func advance(now: Double, hold: Double) {
        let previous = lastTick ?? now
        lastTick = now
        guard hold > 0 else { peak = level; return }
        guard let held = peak else { return }
        let decay = max(0, now - max(previous, holdUntil)) * 12
        if decay > 0 {
            let next = max(level ?? -100, held - decay)
            peak = next <= -99 && level == nil ? nil : next
        }
    }

    func isClipped(now: Double, reset: Double) -> Bool {
        guard let clippedAt else { return false }
        return reset <= 0 || now - clippedAt < reset
    }
    mutating func resetClip() { clippedAt = nil }
}
