import SwiftUI

/// Retouching of faces: one tool at a time, all of them add up.
struct SkinPanel: View {
    enum Tool: String, CaseIterable {
        case smooth = "Smooth", tone = "Tone", spots = "Spots", eyes = "Eyes", teeth = "Teeth"
        var path: WritableKeyPath<SkinEdit, Double> {
            switch self {
            case .smooth: return \.smooth
            case .tone: return \.tone
            case .spots: return \.spots
            case .eyes: return \.eyes
            case .teeth: return \.teeth
            }
        }
    }

    let skin: SkinEdit
    /// `live` while a finger is still down (one undo step), then `done`.
    let change: (_ live: Bool, (inout SkinEdit) -> Void) -> Void
    let done: () -> Void
    @State private var tool = Tool.smooth

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) { ForEach(Tool.allCases, id: \.self) { button($0) } }
            slider("Amount", tool.path)
            slider("Texture", \.texture)
                .disabled(tool != .smooth || skin.smooth == 0)
                .opacity(tool == .smooth ? (skin.smooth == 0 ? 0.4 : 1) : 0)
                .accessibilityHidden(tool != .smooth)
            HStack(spacing: 8) {
                Button("All faces") { change(false) { $0.allFaces.toggle() } }
                    .tint(skin.allFaces ? Color.accentColor : Color.secondary)
                    .accessibilityAddTraits(skin.allFaces ? .isSelected : [])
                Button("Reset") { change(false) { $0 = SkinEdit() } }
                    .tint(.secondary)
                    .disabled(skin == SkinEdit())
                Spacer(minLength: 0)
            }
            .buttonStyle(.bordered)
            .font(.subheadline.weight(.medium))
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
    }

    private func button(_ t: Tool) -> some View {
        let open = t == tool, on = skin[keyPath: t.path] > 0
        return Button { tool = t } label: {
            Text(t.rawValue)
                .font(.subheadline.weight(open ? .bold : .medium))
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(open ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(open ? Color.accentColor.opacity(0.15) : Color(.tertiarySystemFill), in: Capsule())
                .overlay(alignment: .topTrailing) {
                    if on { Circle().fill(Color.accentColor).frame(width: 7, height: 7).padding(3) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.rawValue)
        .accessibilityValue(on ? "\(Int(skin[keyPath: t.path]))" : "Off")
        .accessibilityAddTraits(open ? .isSelected : [])
    }

    private func slider(_ name: String, _ path: WritableKeyPath<SkinEdit, Double>) -> some View {
        HStack(spacing: 8) {
            Text(name).frame(width: 58, alignment: .leading)
            Slider(value: Binding(get: { skin[keyPath: path] }, set: { v in change(true) { $0[keyPath: path] = v } }), in: 0...100, step: 1) {
                Text(name)
            } onEditingChanged: { if !$0 { done() } }
            Text("\(Int(skin[keyPath: path]))").monospacedDigit().frame(width: 30, alignment: .trailing)
        }
        .font(.subheadline.weight(.medium))
        .frame(height: 34)
    }
}
