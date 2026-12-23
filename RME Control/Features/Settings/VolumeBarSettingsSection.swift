import SwiftUI

struct VolumeBarSettingsSection: View {
    let viewModel: SettingsViewModel

    var body: some View {
        let preferences = viewModel.volumeBar
        VStack(spacing: 16) {
            SettingsCard("Volume display", subtitle: "Choose the original menu bar popover or a floating, draggable widget.") {
                SettingsPickerRow("Display style", selection: viewModel.volumeBarBinding(\.style)) {
                    Text("Original menu bar").tag(VolumeBarStyle.original)
                    Text("Floating volume widget").tag(VolumeBarStyle.widget)
                }
                if preferences.style == .widget {
                    Divider()
                    SettingsPickerRow("Orientation", selection: viewModel.volumeBarBinding(\.orientation)) {
                        Text("Vertical").tag(VolumeBarOrientation.vertical)
                        Text("Horizontal").tag(VolumeBarOrientation.horizontal)
                    }
                    SettingsToggleRow(title: "Show live meters", description: "Turn off to display only the volume slider.", isOn: viewModel.volumeBarBinding(\.showLiveMeters))
                    if preferences.showLiveMeters {
                        SettingsPickerRow("Meter theme", selection: viewModel.volumeBarBinding(\.meterTheme)) {
                            ForEach(VolumeBarMeterTheme.allCases, id: \.self) { theme in
                                Text(LocalizedStringKey(theme.title)).tag(theme)
                            }
                        }
                    } else if preferences.orientation == .horizontal {
                        SettingsPickerRow("Volume bar theme", selection: viewModel.volumeBarBinding(\.soloTheme)) {
                            ForEach(VolumeBarSoloTheme.allCases, id: \.self) { theme in
                                Text(LocalizedStringKey(theme.title)).tag(theme)
                            }
                        }
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Background transparency")
                            Text("Only the widget background fades; bars and text stay visible.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Slider(value: viewModel.volumeBarBinding(\.backgroundTransparency), in: 0...1, step: 0.05)
                            .frame(width: 110)
                            .accessibilityLabel("Background transparency")
                        Text(verbatim: "\(Int((1 - preferences.backgroundOpacity) * 100 + 0.5))%")
                            .font(.caption.monospacedDigit())
                            .frame(width: 36, alignment: .trailing)
                    }
                    SettingsToggleRow(title: "Always show widget", description: "Keep the widget visible even when the volume is not changing.", isOn: viewModel.volumeBarBinding(\.alwaysVisible))
                    SettingsPickerRow("Auto-hide delay", selection: viewModel.volumeBarBinding(\.autoHideDelay)) {
                        ForEach([1.0, 1.5, 2.0, 3.0, 5.0, 10.0], id: \.self) { seconds in
                            Text(verbatim: String(format: "%g s", seconds)).tag(seconds)
                        }
                    }
                    .disabled(preferences.alwaysVisible)
                    HStack {
                        Button("Preview / customize") { viewModel.onPreviewVolumeBar?() }
                        Button("Reset position and size") { viewModel.onResetVolumeBarLayout?() }
                    }
                    Text("The widget follows the output selected for keyboard volume control. Other outputs can still be adjusted in TotalMix.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Drag the title or speaker icon to move the widget. Drag its lower-right corner to resize. Right-click the title to finish customizing.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if preferences.style == .widget && preferences.showLiveMeters {
                SettingsCard("Audio metering", subtitle: "Signal level in dBFS is separate from the volume setting in dB.") {
                    SettingsPickerRow("Meter source", selection: viewModel.volumeBarBinding(\.meterSource)) {
                        Text("Selected output").tag(VolumeBarMeterSource.output)
                        Text("Hardware inputs").tag(VolumeBarMeterSource.input)
                    }
                    if preferences.meterSource == .input {
                        inputPicker("Left meter", selection: viewModel.volumeBarBinding(\.leftInputID))
                        inputPicker("Right meter", selection: viewModel.volumeBarBinding(\.rightInputID))
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Incoming meter updates").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: viewModel.volumeBarMeterStatus?() ?? "Unavailable")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    SettingsToggleRow(title: "Defer full mixer sync", description: "Reduce full-state requests while live meters are visible (up to 60 seconds between refreshes). Requires TotalMix OSC Send changes to be enabled.", isOn: viewModel.volumeBarBinding(\.deferPeriodicMixerSync))
                    Text("For responsive live meters, enable level data and Send changes in TotalMix OSC settings, and disable its OSC Peak Hold. The widget has its own independent peak hold.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    SettingsToggleRow(title: "Peak hold", description: "Hold the highest recent signal level before it falls.", isOn: viewModel.volumeBarBinding(\.peakHold))
                    SettingsPickerRow("Peak hold duration", selection: viewModel.volumeBarBinding(\.peakHoldDuration)) {
                        ForEach([1.0, 2.0, 3.0, 5.0], id: \.self) { seconds in
                            Text(verbatim: String(format: "%g s", seconds)).tag(seconds)
                        }
                    }.disabled(!preferences.peakHold)
                    Divider()
                    SettingsToggleRow(title: "Clipping indicator", description: "Show a red indicator when TotalMix reports full scale.", isOn: viewModel.volumeBarBinding(\.showClipping))
                    SettingsPickerRow("Clipping reset", selection: viewModel.volumeBarBinding(\.clipResetSeconds)) {
                        Text("Manual reset").tag(0.0)
                        Text("After 3 seconds").tag(3.0)
                        Text("After 5 seconds").tag(5.0)
                    }.disabled(!preferences.showClipping)
                    Text("Click the red CLIP indicator to clear it. Meter readings require live TotalMix OSC level messages.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .controlSize(.small)
    }

    private func inputPicker(_ title: LocalizedStringKey, selection: Binding<UUID?>) -> some View {
        SettingsPickerRow(title, selection: selection) {
            Text("None").tag(nil as UUID?)
            ForEach(viewModel.inputs) { input in
                Text(verbatim: viewModel.inputLabel(for: input.id)).tag(Optional(input.id))
            }
        }
    }
}
