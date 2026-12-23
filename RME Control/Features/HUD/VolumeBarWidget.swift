import AppKit
import SwiftUI
import Combine

struct VolumeBarReading: Equatable {
    var level: Double?
    var peak: Double?
    var clipped = false
}
@MainActor final class VolumeBarMeterDisplay: ObservableObject {
    @Published var readings = [VolumeBarReading(), VolumeBarReading()]
}
@MainActor final class VolumeBarDisplay: ObservableObject {
    let meters = VolumeBarMeterDisplay()
    @Published var previewing = false
    var editingOutputID: UUID?
}

/// Presentation only: no changes to the OSC, metering, or fader data path.
private struct VolumeBarPalette {
    let background: Color
    let muted: Color
    let accent: Color
    let track: Color
    let knob: Color
    let signal: Color
    let radius: CGFloat

    static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(red: r, green: g, blue: b)
    }

    static func meter(_ theme: VolumeBarMeterTheme) -> Self {
        switch theme {
        case .studioClassic:
            Self(background: rgb(0.13, 0.16, 0.17), muted: rgb(0.65, 0.70, 0.72),
                 accent: rgb(0.88, 0.91, 0.92), track: rgb(0.065, 0.09, 0.10),
                 knob: rgb(0.73, 0.77, 0.79), signal: rgb(0.27, 0.85, 0.29), radius: 7)
        case .modernMacOS:
            Self(background: rgb(0.18, 0.18, 0.20), muted: rgb(0.72, 0.72, 0.76),
                 accent: .white, track: rgb(0.29, 0.29, 0.32),
                 knob: rgb(0.92, 0.92, 0.94), signal: rgb(0.43, 0.88, 0.68), radius: 11)
        case .neonStudio:
            Self(background: rgb(0.07, 0.09, 0.13), muted: rgb(0.58, 0.72, 0.82),
                 accent: rgb(0.36, 0.82, 0.99), track: rgb(0.10, 0.17, 0.23),
                 knob: rgb(0.36, 0.82, 0.99), signal: rgb(0.10, 0.75, 0.93), radius: 7)
        case .hardwareLED:
            Self(background: rgb(0.086, 0.11, 0.098), muted: rgb(0.60, 0.70, 0.65),
                 accent: rgb(0.49, 0.91, 0.65), track: rgb(0.16, 0.21, 0.18),
                 knob: rgb(0.74, 0.79, 0.76), signal: rgb(0.27, 0.84, 0.49), radius: 7)
        }
    }

    static func solo(_ theme: VolumeBarSoloTheme) -> Self {
        switch theme {
        case .macOSGlass:
            Self(background: rgb(0.15, 0.16, 0.18), muted: rgb(0.77, 0.78, 0.82),
                 accent: .white, track: rgb(0.29, 0.30, 0.33),
                 knob: .white, signal: rgb(0.93, 0.93, 0.96), radius: 10)
        case .studioBlue:
            Self(background: rgb(0.07, 0.09, 0.13), muted: rgb(0.68, 0.76, 0.83),
                 accent: rgb(0.37, 0.80, 0.98), track: rgb(0.15, 0.20, 0.26),
                 knob: .white, signal: rgb(0.13, 0.61, 0.89), radius: 6)
        case .ultraMinimal:
            Self(background: rgb(0.085, 0.085, 0.09), muted: rgb(0.77, 0.77, 0.79),
                 accent: .white, track: rgb(0.27, 0.27, 0.28),
                 knob: .white, signal: .white, radius: 11)
        case .segmentedHardware:
            Self(background: rgb(0.075, 0.105, 0.095), muted: rgb(0.63, 0.75, 0.70),
                 accent: rgb(0.43, 0.90, 0.70), track: rgb(0.16, 0.23, 0.20),
                 knob: .white, signal: rgb(0.17, 0.72, 0.49), radius: 6)
        }
    }
}

struct VolumeBarWidget: View {
    let viewModel: MixerViewModel
    let outputID: UUID?
    let preferences: VolumeBarPreferences
    @ObservedObject var display: VolumeBarDisplay
    let onInteraction: (Bool) -> Void
    let onFinishPreview: () -> Void
    let onResetClip: () -> Void
    let onResize: (NSPoint, NSRect, Bool) -> Void
    let onMove: (NSPoint, NSRect, Bool) -> Void

    static func baseSize(_ orientation: VolumeBarOrientation, showMeters: Bool, soloTheme: VolumeBarSoloTheme = .segmentedHardware) -> NSSize {
        switch (orientation, showMeters) {
        case (.vertical, true): NSSize(width: 88, height: 205)
        case (.horizontal, true): NSSize(width: 280, height: 104)
        case (.vertical, false): NSSize(width: 45, height: 170)
        case (.horizontal, false): NSSize(width: 205, height: soloTheme.height)
        }
    }
    static func baseSize(_ preferences: VolumeBarPreferences) -> NSSize {
        baseSize(preferences.orientation, showMeters: preferences.showLiveMeters, soloTheme: preferences.soloTheme)
    }

    private var isHorizontalSolo: Bool { !preferences.showLiveMeters && preferences.orientation == .horizontal }
    private var palette: VolumeBarPalette {
        isHorizontalSolo ? .solo(preferences.soloTheme) : .meter(preferences.showLiveMeters ? preferences.meterTheme : .hardwareLED)
    }
    private var background: Color { palette.background }
    private var muted: Color { palette.muted }
    private var accent: Color { palette.accent }
    private var track: Color { palette.track }
    private var volumeReadoutColor: Color {
        preferences.showLiveMeters && preferences.meterTheme == .neonStudio ? accent : .white
    }

    private var volume: Double { outputID.map { viewModel.outputValue($0) } ?? 0 }
    private var volumeText: String {
        guard outputID != nil else { return "—" }
        return volume <= 0.005 ? "−∞" : String(format: "%.1f", FaderMath.db(for: volume))
    }
    var body: some View {
        GeometryReader { geometry in
            let base = Self.baseSize(preferences)
            let scale = min(geometry.size.width / base.width, geometry.size.height / base.height)
            Group {
                if isHorizontalSolo { horizontalSolo(scale: scale) }
                else { content(scale: scale) }
            }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .onDisappear { finishFader() }
    }

    private func content(scale: CGFloat) -> some View {
        VStack(spacing: 2 * scale) {
            header(scale: scale)
            Rectangle().fill(track).frame(height: 1 * scale)
            if preferences.showLiveMeters {
                if preferences.orientation == .vertical { vertical(scale: scale) } else { horizontal(scale: scale) }
            } else if preferences.orientation == .vertical {
                VStack(spacing: 3 * scale) {
                    reading(scale: scale, "VOLUME", value: volumeText, unit: "dB", color: volumeReadoutColor).frame(height: 30 * scale)
                    fader(scale: scale, vertical: true).frame(width: 18 * scale, height: 100 * scale)
                }
            } else {
                HStack(spacing: 5 * scale) {
                    fader(scale: scale, vertical: false).frame(height: 17 * scale)
                    reading(scale: scale, "VOLUME", value: volumeText, unit: "dB", color: volumeReadoutColor,
                            alignment: .trailing, compact: true)
                        .frame(width: 58 * scale, alignment: .trailing)
                }
            }
            if preferences.orientation == .horizontal {
                Spacer(minLength: 0)
                footer(scale: scale)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) {
            if preferences.orientation == .vertical { footer(scale: scale).padding(.horizontal, 2 * scale).padding(.bottom, 1 * scale) }
        }
        .padding(.horizontal, (preferences.orientation == .vertical ? 1 : 2) * scale)
        .padding(.top, 2 * scale)
        .padding(.bottom, 1 * scale)
        .foregroundStyle(.white)
        .background(background.opacity(preferences.backgroundOpacity))
        .clipShape(RoundedRectangle(cornerRadius: palette.radius * scale))
        .overlay(RoundedRectangle(cornerRadius: palette.radius * scale).strokeBorder(track.opacity(preferences.backgroundOpacity), lineWidth: 1 * scale))
    }

    private func footer(scale: CGFloat) -> some View {
            HStack {
                if display.previewing {
                    Button("Done", action: onFinishPreview)
                        .buttonStyle(.plain).font(.system(size: 7 * scale, weight: .semibold))
                }
                Spacer()
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 8 * scale, weight: .medium))
                    .foregroundStyle(muted)
                    .frame(width: 11 * scale, height: 9 * scale)
                    .overlay(VolumeBarWindowHandle(kind: .resize, onChange: onResize))
                    .help("Drag to resize")
            }
    }

    private func header(scale: CGFloat) -> some View {
        HStack(spacing: 3 * scale) {
            Image(systemName: outputID.map { viewModel.outputSymbolName(for: $0) } ?? "speaker.fill")
                .foregroundStyle(preferences.showLiveMeters && preferences.meterTheme == .neonStudio ? accent : .white)
            Text(verbatim: outputID.map { viewModel.outputName(for: $0) } ?? String(localized: "No output"))
                .lineLimit(1)
            if preferences.showLiveMeters && preferences.meterSource == .input {
                Text("IN").font(.system(size: 7 * scale, weight: .bold)).foregroundStyle(accent)
            }
            if outputID.map({ viewModel.isOutputMuted($0) }) == true {
                Image(systemName: "speaker.slash.fill").foregroundStyle(.orange)
            }
        }
        .font(.system(size: 10 * scale, weight: .medium))
        .frame(maxWidth: .infinity, minHeight: 14 * scale)
        .overlay(VolumeBarWindowHandle(kind: .move, onChange: onMove, onSecondaryClick: onFinishPreview))
        .help("Drag to move")
    }

    private func reading(scale: CGFloat, _ label: String, value: String, unit: String, color: Color, alignment: HorizontalAlignment = .center, compact: Bool = false) -> some View {
        VStack(alignment: alignment, spacing: 1 * scale) {
            Text(LocalizedStringKey(compact ? label + " " + unit : label))
                .font(.system(size: 7 * scale, weight: .semibold)).foregroundStyle(muted)
            Text(verbatim: value).font(.system(size: 11 * scale, weight: .semibold, design: .monospaced))
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
            if !compact { Text(verbatim: unit).font(.system(size: 6.5 * scale)).foregroundStyle(muted) }
        }
    }

    private func clipButton(scale: CGFloat) -> some View {
        VolumeBarClipButton(scale: scale, meters: display.meters, enabled: preferences.showClipping,
                            muted: muted, track: track, onResetClip: onResetClip)
    }

    private func peakLabel(scale: CGFloat, alignment: HorizontalAlignment = .center, compact: Bool = false) -> some View {
        VolumeBarPeakLabel(scale: scale, meters: display.meters, preferences: preferences,
                           muted: muted, accent: accent, alignment: alignment, compact: compact)
    }

    private func vertical(scale: CGFloat) -> some View {
        // The two readouts and both meter/fader axes are independently centered.
        // Fixed matching row heights keep the slider and both LED strips aligned.
        HStack(alignment: .bottom, spacing: 1.5 * scale) {
            VStack(spacing: 0 * scale) {
                VStack(alignment: .trailing, spacing: 0 * scale) {
                    ForEach([0, -12, -24, -36, -48, -60], id: \.self) { db in
                        Text(verbatim: "\(db)").font(.system(size: 5.5 * scale, design: .monospaced)).foregroundStyle(muted)
                        if db != -60 { Spacer(minLength: 0) }
                    }
                }.frame(height: 126 * scale)
                Color.clear.frame(height: 11 * scale)
            }.frame(width: 11 * scale)
            VStack(spacing: 2 * scale) {
                peakLabel(scale: scale).frame(height: 30 * scale)
                clipButton(scale: scale).frame(height: 11 * scale)
                HStack(spacing: 3 * scale) {
                    ledMeter(scale: scale, 0, vertical: true)
                    ledMeter(scale: scale, 1, vertical: true)
                }.frame(width: 15 * scale, height: 126 * scale)
                HStack(spacing: 3 * scale) {
                    Text("L").frame(width: 6 * scale)
                    Text("R").frame(width: 6 * scale)
                }.font(.system(size: 7 * scale)).foregroundStyle(muted).frame(height: 9 * scale)
            }.frame(width: 33 * scale)
            Rectangle().fill(track).frame(width: 1 * scale, height: 167 * scale)
            VStack(spacing: 2 * scale) {
                reading(scale: scale, "VOLUME", value: volumeText, unit: "dB", color: volumeReadoutColor).frame(height: 30 * scale)
                Color.clear.frame(height: 11 * scale)
                fader(scale: scale, vertical: true).frame(width: 16 * scale, height: 126 * scale)
                Color.clear.frame(height: 9 * scale)
            }.frame(width: 34 * scale)
        }
        .frame(maxWidth: .infinity)
    }

    private func horizontal(scale: CGFloat) -> some View {
        VStack(spacing: 3 * scale) {
            HStack(spacing: 5 * scale) {
                VStack(spacing: 3 * scale) {
                    ForEach(0..<2, id: \.self) { index in
                        HStack(spacing: 3 * scale) {
                            Text(index == 0 ? "L" : "R").font(.system(size: 6.5 * scale)).foregroundStyle(muted).frame(width: 9 * scale)
                            ledMeter(scale: scale, index, vertical: false).frame(height: 8 * scale)
                        }
                    }
                    HStack(spacing: 4 * scale) {
                        clipButton(scale: scale)
                        Spacer(minLength: 0)
                        Text("−60").font(.system(size: 7 * scale, design: .monospaced))
                        Spacer(minLength: 0)
                        Text("0 dBFS").font(.system(size: 7 * scale, design: .monospaced))
                    }.foregroundStyle(muted).frame(height: 11 * scale)
                }
                peakLabel(scale: scale, alignment: .trailing, compact: true)
                    .frame(width: 58 * scale, alignment: .trailing)
            }
            Rectangle().fill(track).frame(height: 1 * scale)
            HStack(spacing: 5 * scale) {
                HStack(spacing: 3 * scale) {
                    Image(systemName: "volume.2.fill").font(.system(size: 6.5 * scale)).foregroundStyle(muted).frame(width: 9 * scale)
                    fader(scale: scale, vertical: false).frame(height: 17 * scale)
                }
                reading(scale: scale, "VOLUME", value: volumeText, unit: "dB", color: volumeReadoutColor, alignment: .trailing, compact: true)
                    .frame(width: 58 * scale, alignment: .trailing)
            }
        }
    }

    private func ledMeter(scale: CGFloat, _ index: Int, vertical: Bool) -> some View {
        VolumeBarLEDStrip(scale: scale, meters: display.meters, index: index, vertical: vertical,
                          preferences: preferences, palette: palette)
    }

    private func fader(scale: CGFloat, vertical: Bool) -> some View {
        GeometryReader { geo in
            let knob: CGFloat = (vertical ? 12 : 10) * scale
            let length = vertical ? geo.size.height : geo.size.width
            let travel = max(1, length - knob)
            let position = knob / 2 + travel * CGFloat(min(max(volume, 0), 1))
            ZStack {
                Capsule().fill(preferences.showLiveMeters && preferences.meterTheme != .hardwareLED ? track : Color.black.opacity(0.7))
                    .frame(width: vertical ? 2 * scale : travel, height: vertical ? travel : 2 * scale)
                RoundedRectangle(cornerRadius: 3 * scale).fill(palette.knob)
                    .overlay {
                        Rectangle().fill(Color.black.opacity(0.50))
                            .frame(width: vertical ? 9 * scale : 1 * scale, height: vertical ? 1 * scale : 11 * scale)
                    }
                    .frame(width: vertical ? 12 * scale : knob, height: vertical ? knob : 15 * scale)
                    .position(x: vertical ? geo.size.width / 2 : position,
                              y: vertical ? geo.size.height - position : geo.size.height / 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                let axis = vertical ? geo.size.height - event.location.y : event.location.x
                setFaderValue(Double(min(max((axis - knob / 2) / travel, 0), 1)))
            }.onEnded { _ in finishFader() })
            .opacity(outputID != nil && viewModel.isConnected ? 1 : 0.45)
        }
        .accessibilityLabel("Volume")
        .accessibilityValue(volumeText + " dB")
    }

    /// Volume-only themes use the volume setting, never the audio signal level.
    private func setFaderValue(_ value: Double) {
        guard let outputID, viewModel.isConnected else { return }
        if display.editingOutputID == nil {
            display.editingOutputID = outputID
            onInteraction(true)
            viewModel.setDragInProgress(true)
            if viewModel.isOutputMuted(outputID), viewModel.unmuteOnVolumeChange {
                viewModel.setOutputMuted(false, for: outputID)
            }
        }
        viewModel.setOutputValueLocally(value, for: outputID)
        viewModel.sendVolume(value, for: outputID)
    }

    private func horizontalSolo(scale: CGFloat) -> some View {
        let theme = preferences.soloTheme
        return Group {
            if theme == .ultraMinimal {
                HStack(spacing: 4 * scale) {
                    soloOutputLabel(scale: scale, iconOnly: true)
                        .frame(width: 13 * scale, height: 16 * scale)
                        .overlay(VolumeBarWindowHandle(kind: .move, onChange: onMove, onSecondaryClick: onFinishPreview))
                        .help("Drag to move")
                    soloTrack(scale: scale).frame(height: 16 * scale)
                    soloValue(scale: scale)
                    if display.previewing {
                        Button("Done", action: onFinishPreview)
                            .buttonStyle(.plain).font(.system(size: 7 * scale))
                    }
                    soloResizeHandle(scale: scale)
                }
                .padding(.horizontal, 5 * scale)
            } else {
                VStack(spacing: 3 * scale) {
                    HStack(spacing: 4 * scale) {
                        soloOutputLabel(scale: scale)
                        Spacer(minLength: 2 * scale)
                        soloValue(scale: scale)
                    }
                    .frame(height: 13 * scale)
                    .overlay(VolumeBarWindowHandle(kind: .move, onChange: onMove, onSecondaryClick: onFinishPreview))
                    .help("Drag to move")
                    soloTrack(scale: scale).frame(height: theme == .macOSGlass ? 7 * scale : 9 * scale)
                    HStack(spacing: 2 * scale) {
                        if display.previewing {
                            Button("Done", action: onFinishPreview)
                                .buttonStyle(.plain).font(.system(size: 7 * scale))
                        } else if theme == .studioBlue {
                            Text("−∞").font(.system(size: 6 * scale)).foregroundStyle(muted)
                        }
                        Spacer(minLength: 0)
                        if theme == .studioBlue {
                            Text("0 dB").font(.system(size: 6 * scale)).foregroundStyle(muted)
                            Spacer(minLength: 0)
                        }
                        soloResizeHandle(scale: scale)
                    }.frame(height: 8 * scale)
                }
                .padding(.horizontal, 5 * scale)
                .padding(.vertical, 2 * scale)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(background.opacity(preferences.backgroundOpacity))
        .clipShape(RoundedRectangle(cornerRadius: palette.radius * scale))
        .overlay(RoundedRectangle(cornerRadius: palette.radius * scale)
            .strokeBorder(track.opacity(preferences.backgroundOpacity * 0.7), lineWidth: 0.5 * scale))
    }

    private func soloOutputLabel(scale: CGFloat, iconOnly: Bool = false) -> some View {
        HStack(spacing: 3 * scale) {
            Image(systemName: outputID.map { viewModel.isOutputMuted($0) ? "speaker.slash.fill" : viewModel.outputSymbolName(for: $0) } ?? "speaker.fill")
                .foregroundStyle(accent)
            if !iconOnly {
                Text(verbatim: outputID.map { viewModel.outputName(for: $0) } ?? String(localized: "No output"))
                    .foregroundStyle(muted)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 8 * scale, weight: .medium))
    }

    private func soloValue(scale: CGFloat) -> some View {
        HStack(spacing: 2 * scale) {
            Text(verbatim: volumeText)
                .font(.system(size: (preferences.soloTheme == .ultraMinimal ? 8 : 12) * scale, weight: .semibold, design: .monospaced))
            Text("dB").font(.system(size: 7 * scale, weight: .medium))
        }.foregroundStyle(accent).fixedSize()
    }

    private func soloResizeHandle(scale: CGFloat) -> some View {
        Image(systemName: "arrow.down.right.and.arrow.up.left")
            .font(.system(size: 7 * scale, weight: .medium))
            .foregroundStyle(muted)
            .frame(width: 10 * scale, height: 9 * scale)
            .overlay(VolumeBarWindowHandle(kind: .resize, onChange: onResize))
            .help("Drag to resize")
    }

    private func soloTrack(scale: CGFloat) -> some View {
        GeometryReader { geo in
            let fill = CGFloat(min(max(volume, 0), 1))
            let theme = preferences.soloTheme
            let thickness = (theme == .ultraMinimal ? 3.5 : theme == .macOSGlass ? 5 : 7) * scale
            ZStack {
                if theme == .segmentedHardware {
                    Canvas { context, size in
                        let count = 24
                        let gap = 0.9 * scale
                        let cell = max(0, (size.width - CGFloat(count - 1) * gap) / CGFloat(count))
                        for i in 0..<count {
                            let rect = CGRect(x: CGFloat(i) * (cell + gap), y: 0, width: cell, height: size.height)
                            context.fill(Path(roundedRect: rect, cornerRadius: 0.6 * scale), with: .color(track))
                            let fraction = min(1, max(0, fill * CGFloat(count) - CGFloat(i)))
                            if fraction > 0 {
                                let lit = CGRect(x: rect.minX, y: 0, width: cell * fraction, height: size.height)
                                context.fill(Path(roundedRect: lit, cornerRadius: 0.6 * scale), with: .color(i >= 10 ? accent : palette.signal))
                            }
                        }
                    }.frame(height: thickness)
                } else {
                    ZStack(alignment: .leading) {
                        Capsule().fill(track)
                        Rectangle().fill(palette.signal).frame(width: geo.size.width * fill)
                    }
                    .frame(height: thickness)
                    .clipShape(RoundedRectangle(cornerRadius: theme == .studioBlue ? 2 * scale : thickness / 2))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                setFaderValue(Double(min(max(event.location.x / max(1, geo.size.width), 0), 1)))
            }.onEnded { _ in finishFader() })
            .opacity(outputID != nil && viewModel.isConnected ? 1 : 0.45)
        }
        .accessibilityLabel("Volume")
        .accessibilityValue(volumeText + " dB")
    }

    private func finishFader() {
        guard let outputID = display.editingOutputID else { return }
        display.editingOutputID = nil
        viewModel.setDragInProgress(false)
        if viewModel.isConnected { viewModel.sendVolume(viewModel.outputValue(outputID), for: outputID) }
        onInteraction(false)
    }
}

/// Isolate high-frequency updates from window handles, the fader, and widget layout.
private struct VolumeBarLEDStrip: View {
    let scale: CGFloat
    @ObservedObject var meters: VolumeBarMeterDisplay
    let index: Int
    let vertical: Bool
    let preferences: VolumeBarPreferences
    let palette: VolumeBarPalette

    var body: some View {
        let reading = meters.readings[index]
        let count = vertical ? 42 : 64
        Canvas { context, size in
            if preferences.meterTheme != .hardwareLED {
                drawContinuous(context: context, size: size, reading: reading)
                return
            }
            let gap: CGFloat = 0.40 * scale
            let length = vertical ? size.height : size.width
            let segment = max(0, (length - CGFloat(count - 1) * gap) / CGFloat(count))
            let position = min(Double(count), max(0, ((reading.level ?? -60) + 60) / 60 * Double(count)))
            for i in 0..<count {
                let db = -60 + Double(i + 1) * 60 / Double(count)
                let lower = db - 60 / Double(count)
                let held = preferences.peakHold && (reading.peak.map {
                    $0 > -60 && $0 >= lower && ($0 < db || i == count - 1)
                } ?? false)
                let fraction = CGFloat(min(1, max(0, position - Double(i))))
                let clip = preferences.showClipping && reading.clipped && i == count - 1
                let color = clip ? Color.red : held ? Color(red: 0.98, green: 0.89, blue: 0.40) :
                    (db > -6 ? .orange : db > -12 ? .yellow : Color(red: 0.27, green: 0.84, blue: 0.49))
                let offset = CGFloat(i) * (segment + gap)
                let rect = vertical
                    ? CGRect(x: 0, y: size.height - segment - offset, width: size.width, height: segment)
                    : CGRect(x: offset, y: 0, width: segment, height: size.height)
                context.fill(Path(rect), with: .color(palette.track))
                let fill = held || clip ? 1 : fraction
                if fill > 0 {
                    let lit = vertical
                        ? CGRect(x: rect.minX, y: rect.maxY - segment * fill, width: rect.width, height: segment * fill)
                        : CGRect(x: rect.minX, y: rect.minY, width: segment * fill, height: rect.height)
                    context.fill(Path(lit), with: .color(color))
                }
            }
        }
        .transaction { $0.animation = nil }
        .accessibilityLabel(index == 0 ? "Left audio level" : "Right audio level")
        .accessibilityValue(reading.level.map { String(format: "%.1f dBFS", $0) } ?? "No signal")
    }

    private func drawContinuous(context: GraphicsContext, size: CGSize, reading: VolumeBarReading) {
        let bounds = CGRect(origin: .zero, size: size)
        let radius = preferences.meterTheme == .modernMacOS ? 1.6 * scale : 0.6 * scale
        let shape = Path(roundedRect: bounds, cornerRadius: radius)
        var clippedContext = context
        clippedContext.clip(to: shape)
        clippedContext.fill(shape, with: .color(palette.track))
        let length = vertical ? size.height : size.width
        func normalized(_ db: Double) -> CGFloat { CGFloat(min(1, max(0, (db + 60) / 60))) }
        func interval(_ start: CGFloat, _ end: CGFloat) -> CGRect {
            vertical
                ? CGRect(x: 0, y: size.height - end * length, width: size.width, height: (end - start) * length)
                : CGRect(x: start * length, y: 0, width: (end - start) * length, height: size.height)
        }
        let level = normalized(reading.level ?? -60)
        let classic = preferences.meterTheme == .studioClassic
        let greenEnd = classic ? min(level, normalized(-12)) : level
        if greenEnd > 0 { clippedContext.fill(Path(interval(0, greenEnd)), with: .color(palette.signal)) }
        if classic && level > greenEnd {
            let yellowEnd = min(level, normalized(-6))
            if yellowEnd > greenEnd { clippedContext.fill(Path(interval(greenEnd, yellowEnd)), with: .color(.yellow)) }
            if level > yellowEnd { clippedContext.fill(Path(interval(yellowEnd, level)), with: .color(.orange)) }
        }
        if preferences.peakHold, let peak = reading.peak, peak > -60 {
            let end = normalized(peak)
            let start = max(0, end - 1.2 * scale / max(1, length))
            clippedContext.fill(Path(interval(start, end)), with: .color(.yellow))
        }
        if preferences.showClipping && reading.clipped {
            let start = max(0, 1 - 2 * scale / max(1, length))
            clippedContext.fill(Path(interval(start, 1)), with: .color(.red))
        }
    }

}

private struct VolumeBarPeakLabel: View {
    let scale: CGFloat
    @ObservedObject var meters: VolumeBarMeterDisplay
    let preferences: VolumeBarPreferences
    let muted: Color
    let accent: Color
    let alignment: HorizontalAlignment
    let compact: Bool

    var body: some View {
        let value = meters.readings.compactMap { preferences.peakHold ? $0.peak : $0.level }.max()
        let text = value.map { $0 <= -99 ? "−∞" : String(format: "%.1f", $0) } ?? "—"
        let clipped = preferences.showClipping && meters.readings.contains { $0.clipped }
        VStack(alignment: alignment, spacing: 1 * scale) {
            Text(compact ? "PEAK dBFS" : "PEAK").font(.system(size: 6.5 * scale, weight: .semibold)).foregroundStyle(muted)
            Text(verbatim: text).font(.system(size: 11 * scale, weight: .semibold, design: .monospaced))
                .foregroundStyle(clipped ? Color.red : accent).lineLimit(1).minimumScaleFactor(0.7)
            if !compact { Text("dBFS").font(.system(size: 6.5 * scale)).foregroundStyle(muted) }
        }
        .transaction { $0.animation = nil }
    }
}

private struct VolumeBarClipButton: View {
    let scale: CGFloat
    @ObservedObject var meters: VolumeBarMeterDisplay
    let enabled: Bool
    let muted: Color
    let track: Color
    let onResetClip: () -> Void

    var body: some View {
        let clipped = enabled && meters.readings.contains { $0.clipped }
        Button(action: onResetClip) {
            Text("CLIP").font(.system(size: 7 * scale, weight: .bold, design: .monospaced))
                .foregroundStyle(clipped ? Color.white : muted.opacity(0.55))
                .padding(.horizontal, 3 * scale).padding(.vertical, 2 * scale)
                .background(clipped ? Color.red : track, in: RoundedRectangle(cornerRadius: 3 * scale))
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
        .help("Clear clipping indicators")
        .transaction { $0.animation = nil }
    }
}

struct VolumeBarWindowHandle: NSViewRepresentable {
    enum Kind { case move, resize }
    let kind: Kind
    let onChange: (NSPoint, NSRect, Bool) -> Void
    var onSecondaryClick: (() -> Void)? = nil
    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        view.kind = kind
        return view
    }
    func updateNSView(_ view: Handle, context: Context) {
        view.kind = kind
        view.onChange = onChange
        view.onSecondaryClick = onSecondaryClick
    }
    final class Handle: NSView {
        var kind: Kind = .move
        var onChange: ((NSPoint, NSRect, Bool) -> Void)?
        var onSecondaryClick: (() -> Void)?
        private var start: NSPoint?
        private var initialFrame: NSRect?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            start = NSEvent.mouseLocation
            initialFrame = window?.frame
            if let initialFrame { onChange?(.zero, initialFrame, false) }
        }
        override func mouseDragged(with event: NSEvent) { update(ended: false) }
        override func mouseUp(with event: NSEvent) {
            update(ended: true)
            start = nil
            initialFrame = nil
        }
        override func rightMouseDown(with event: NSEvent) { onSecondaryClick?() }
        override func resetCursorRects() { addCursorRect(bounds, cursor: kind == .move ? .openHand : .crosshair) }
        private func update(ended: Bool) {
            guard let start, let initialFrame else { return }
            let p = NSEvent.mouseLocation
            onChange?(NSPoint(x: p.x - start.x, y: p.y - start.y), initialFrame, ended)
        }
    }
}
