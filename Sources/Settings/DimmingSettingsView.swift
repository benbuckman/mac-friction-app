import SwiftUI

/// The Dimming pane of Settings: how a block dims the screen, with a preview.
struct DimmingSettingsView: View {
    @ObservedObject var settings: DimSettings
    @ObservedObject var dimmer: Dimmer
    @ObservedObject var engine: BlockEngine

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            content.disabled(engine.lockedUntil != nil)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How the screen dims during a block. Turn on any combination.")
                .font(.headline)
            LockBanner(engine: engine)

            LayerRow(title: "Color curve",
                     detail: "Scales each display's color output. Applies on top of everything, including the overlays.",
                     isOn: $settings.curveOn, amount: $settings.curveAmount,
                     amountText: "Dimmed by \(pct(settings.curveAmount)): the screen at \(pct(DimSettings.curveLevel(settings.curveAmount))) brightness")
            LayerRow(title: "Blur overlay",
                     detail: "Blurs everything behind it. Clicks pass through it.",
                     isOn: $settings.blurOn, amount: $settings.blurAmount,
                     amountText: "Strength \(pct(settings.blurAmount))")
            LayerRow(title: "Dark overlay",
                     detail: "A black layer above the blur. Clicks pass through it.",
                     isOn: $settings.darkOn, amount: $settings.darkAmount,
                     amountText: "Darkness \(pct(DimSettings.darkAlpha(settings.darkAmount)))")

            Picker("Fade in over", selection: $settings.fadeInSeconds) {
                Text("No fade: dim at once").tag(0.0)
                Text("10 seconds").tag(10.0)
                Text("30 seconds").tag(30.0)
                Text("1 minute").tag(60.0)
                Text("2 minutes").tag(120.0)
                Text("5 minutes").tag(300.0)
            }
            .frame(width: 320)
            Text("When a block starts, the dimming grows from nothing to full over this time, with a card at the top of the screen counting down. Preview below dims at once.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Screenshots and screen shares show the screen normally: the overlays are hidden from capture, and the color curve isn't captured.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button { dimmer.toggle() } label: {
                    Text(dimmer.isOn ? "Stop preview" : "Preview").font(.title3.bold()).frame(width: 140)
                }
                .buttonStyle(.borderedProminent)
                .tint(dimmer.isOn ? .red : .accentColor)
                .controlSize(.large)
                .keyboardShortcut(dimmer.isOn ? KeyboardShortcut(.escape, modifiers: []) : .defaultAction)
                .disabled(!dimmer.isOn && !settings.anyOn)
                Spacer()
                Text(dimmer.isOn ? "Previewing. Escape stops it." : "")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 600)
    }

    private func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
}

/// One layer: an on/off switch, a slider, and a line saying what the amount means.
private struct LayerRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool
    @Binding var amount: Double
    let amountText: String

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $isOn) { Text(title).font(.headline) }
                    .toggleStyle(.switch)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                Slider(value: $amount, in: 0...1)
                Text(amountText).monospacedDigit().foregroundStyle(isOn ? .primary : .secondary)
            }
            .padding(4)
        }
    }
}
