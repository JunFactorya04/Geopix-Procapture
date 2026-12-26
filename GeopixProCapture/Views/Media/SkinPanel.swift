import SwiftUI

/// Retouching of faces: a preset sets every tool with one tap, each tool can then be moved by itself.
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
            HStack(spacing: 6) {
                ForEach(SkinEdit.Preset.allCases, id: \.self) { button($0) }
                icon("person.2.fill", "All faces", on: skin.allFaces) { change(false) { $0.allFaces.toggle() } }
                icon("arrow.counterclockwise", "Reset", on: false) { change(false) { $0 = SkinEdit() } }
                    .disabled(skin == SkinEdit())
                    .opacity(skin == SkinEdit() ? 0.4 : 1)
            }
            HStack(spacing: 6) { ForEach(Tool.allCases, id: \.self) { button($0) } }
            slider("Amount", tool.path)
            slider("Texture", \.texture)
                .disabled(tool != .smooth || skin.smooth == 0)
                .opacity(tool == .smooth ? (skin.smooth == 0 ? 0.4 : 1) : 0)
                .accessibilityHidden(tool != .smooth)
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
    }

    /// Tapped again it takes everything off.
    private func button(_ p: SkinEdit.Preset) -> some View {
        let on = skin.preset == p
        return Button { change(false) { $0.set(on ? nil : p) } } label: {
            Text(p.rawValue)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(on ? Color.white : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(on ? Color.accentColor : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func icon(_ symbol: String, _ name: String, on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(on ? Color.accentColor : Color.secondary)
                .frame(width: 42, height: 38)
                .background(on ? Color.accentColor.opacity(0.15) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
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
