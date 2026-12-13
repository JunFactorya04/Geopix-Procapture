import ActivityKit
import SwiftUI
import WidgetKit

/// Dynamic Island + Lock Screen: mode, shots, battery and one live line from the box.
struct GeopixLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GeopixActivityAttributes.self) { context in
            LockScreenView(state: context.state, boxName: context.attributes.boxName, stale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let color = ActivityColor.from(hex: state.colorHex)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        ModeIcon(symbol: state.symbol, color: color, size: 34)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(state.mode).font(.headline).lineLimit(1)
                            Text(context.attributes.boxName).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    BatteryLabel(percent: state.battery)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(state.shots)")
                            .font(.system(size: 34, weight: .bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("shots").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        Text(context.isStale ? "Open Geopix to refresh" : state.detail)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(context.isStale ? Color.secondary : color)
                            .lineLimit(1)
                    }
                }
            } compactLeading: {
                Image(systemName: state.symbol).foregroundStyle(color)
            } compactTrailing: {
                Text("\(state.shots)").monospacedDigit().foregroundStyle(color)
                    .contentTransition(.numericText())
            } minimal: {
                Image(systemName: state.symbol).foregroundStyle(color)
            }
            .keylineTint(color)
        }
    }
}

private struct LockScreenView: View {
    let state: GeopixActivityAttributes.ContentState
    let boxName: String
    let stale: Bool

    var body: some View {
        let color = ActivityColor.from(hex: state.colorHex)
        HStack(spacing: 12) {
            ModeIcon(symbol: state.symbol, color: color, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(state.mode).font(.headline)
                    Text(state.running ? "RUNNING" : "IDLE")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(state.running ? Color.green : Color.secondary)
                }
                Text(stale ? "Open Geopix to refresh" : state.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(boxName).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(state.shots)")
                    .font(.system(size: 30, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                BatteryLabel(percent: state.battery)
            }
        }
        .foregroundStyle(.white)
        .padding()
        .opacity(stale ? 0.7 : 1)
    }
}

private struct ModeIcon: View {
    let symbol: String
    let color: Color
    let size: CGFloat

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    }
}

private struct BatteryLabel: View {
    let percent: Int

    var body: some View {
        Label("\(percent)%", systemImage: percent < 20 ? "battery.25" : "battery.75")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(percent < 20 ? Color.red : Color.green)
    }
}
