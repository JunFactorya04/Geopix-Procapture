import SwiftUI

/// Draws a section's settings straight from the box's schema. Each `group` starts a new card.
struct SettingsSections: View {
    @Environment(BoxStore.self) private var store
    let section: BoxSection
    var hiddenKeys: Set<String> = []
    var hiddenGroups: Set<String> = []
    /// Off: no "Settings" title over the first card, on pages that have to fit one screen.
    var showsFirstTitle = true

    var body: some View {
        let cards = section.cards(cfg: store.box.cfg, hiddenKeys: hiddenKeys, hiddenGroups: hiddenGroups)
        ForEach(Array(cards.enumerated()), id: \.offset) { index, card in
            if index > 0 || showsFirstTitle {
                Section(card.title) { rows(card.items) }
            } else {
                Section { rows(card.items) }
            }
        }
    }

    private func rows(_ items: [SettingItem]) -> some View {
        ForEach(items) { SettingRow(item: $0) }
    }
}

/// The value of a `number` setting; a tap opens the wheel.
struct NumberSettingButton: View {
    @Environment(BoxStore.self) private var store
    let item: SettingItem
    @State private var showWheel = false

    var body: some View {
        let key = item.key ?? ""
        let value = store.box.cfg[key]
        Button(item.format(value)) { showWheel = true }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityLabel("\(item.label), \(item.format(value))")
            .accessibilityHint("Opens a picker")
            .sheet(isPresented: $showWheel) {
                NumberWheelSheet(item: item, initial: value) { store.set(key, $0) }
            }
    }
}

/// Two related numbers on one row, such as Min Bulb and Max Bulb.
struct SettingPairRow: View {
    @Environment(BoxStore.self) private var store
    let first: SettingItem
    let second: SettingItem

    var body: some View {
        HStack(spacing: 16) {
            cell(first)
            cell(second)
        }
        .disabled(!store.isLive)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    private func cell(_ item: SettingItem) -> some View {
        HStack(spacing: 6) {
            Text(item.label).lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            NumberSettingButton(item: item)
        }
        .frame(maxWidth: .infinity)
        .opacity(store.isPending(item.key ?? "") ? 0.5 : 1)
    }
}

/// A switch that is left alone while nothing about it changes. The box reports several times a second, and
/// redrawing the switch under a finger loses a quick tap.
private struct BoxToggle: View, Equatable {
    let label: String
    let isOn: Bool
    let change: (Bool) -> Void
    /// Counts taps, so the switch goes back when the value was not taken.
    @State private var taps = 0

    nonisolated static func == (a: BoxToggle, b: BoxToggle) -> Bool { a.label == b.label && a.isOn == b.isOn }

    var body: some View {
        let _ = taps
        Toggle(label, isOn: Binding(get: { isOn }, set: {
            change($0)
            taps += 1
        }))
    }
}

struct SettingRow: View {
    @Environment(BoxStore.self) private var store
    let item: SettingItem
    @State private var confirmAction = false

    var body: some View {
        let key = item.key ?? ""
        let value = store.box.cfg[key]
        let pending = store.isPending(key)
        Group {
            switch item.kind {
            case .toggle:
                BoxToggle(label: item.label, isOn: (value ?? 0) != 0) { store.set(key, $0 ? 1 : 0) }
                    .equatable()
            case .number:
                HStack {
                    Text(item.label)
                    Spacer()
                    NumberSettingButton(item: item)
                }
            case .select:
                SelectRow(item: item, value: Int(value ?? 0)) { store.set(key, Double($0)) }
            case .list:
                Picker(item.label, selection: Binding(
                    get: { Int(store.box.cfg[key] ?? 0) },
                    set: { store.set(key, Double($0)) })) {
                    ForEach(Array(item.options.enumerated()), id: \.offset) { i, option in
                        Text(option).tag(i)
                    }
                }
                .pickerStyle(.menu)
            case .time:
                TimeRow(label: item.label, minutes: Int(value ?? 0)) { store.set(key, Double($0)) }
            case .days:
                DaysRow(label: item.label, mask: Int(value ?? 0)) { store.set(key, Double($0)) }
            case .action:
                actionRow
            case .group, .unknown:
                EmptyView()
            }
        }
        .opacity(pending ? 0.5 : 1)
        .disabled(!store.isLive)
        // Tighter rows so a mode's settings fit one iPhone screen.
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    @ViewBuilder private var actionRow: some View {
        let key = item.key ?? ""
        let busy = store.isBusy(key)
        Button(role: item.danger ? .destructive : nil) {
            if item.confirm { confirmAction = true } else { run() }
        } label: {
            HStack {
                Text(item.label).foregroundStyle(item.danger ? Color.red : Color.accentColor)
                Spacer()
                if busy { ProgressView() }
            }
        }
        .disabled(busy)
        .alert("\(item.label)?", isPresented: $confirmAction) {
            Button("Cancel", role: .cancel) {}
            Button(item.label, role: item.danger ? .destructive : nil) { run() }
        }
    }

    private func run() {
        guard let key = item.key else { return }
        if item.phoneTime {
            store.act(key, Double(BoxStore.localEpoch), toast: key == "time" ? "Box clock set from this phone" : nil)
        } else {
            store.act(key)
        }
    }
}

/// `select` = segmented control. With many or long options it goes under the label.
struct SelectRow: View {
    let item: SettingItem
    let value: Int
    let onChange: (Int) -> Void

    var body: some View {
        let compact = item.options.count <= 3 && item.options.allSatisfy { $0.count <= 10 }
        let picker = Picker(item.label, selection: Binding(get: { value }, set: onChange)) {
            ForEach(Array(item.options.enumerated()), id: \.offset) { i, option in
                Text(option).tag(i)
            }
        }
        .pickerStyle(.segmented)
        .tint(item.accent ? Color.orange : nil)

        if compact {
            HStack {
                Text(item.label)
                Spacer(minLength: 16)
                picker.labelsHidden().fixedSize()
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(item.label)
                picker.labelsHidden()
            }
            .padding(.vertical, 4)
        }
    }
}

/// Minutes of day (0–1439) ↔ a time picker.
struct TimeRow: View {
    let label: String
    let minutes: Int
    let onChange: (Int) -> Void

    private static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    var body: some View {
        DatePicker(label, selection: Binding(
            get: { Date(timeIntervalSince1970: TimeInterval(minutes * 60)) },
            set: { date in
                let parts = Self.utc.dateComponents([.hour, .minute], from: date)
                let m = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                if m != minutes { onChange(m) }
            }), displayedComponents: .hourAndMinute)
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)
    }
}

/// Bitmask, bit 0 = Monday … bit 6 = Sunday.
struct DaysRow: View {
    let label: String
    let mask: Int
    let onChange: (Int) -> Void
    private let letters = ["M", "T", "W", "T", "F", "S", "S"]
    private let names = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
            HStack(spacing: 6) {
                ForEach(0..<7, id: \.self) { bit in
                    let on = mask & (1 << bit) != 0
                    Button {
                        onChange(mask ^ (1 << bit))
                    } label: {
                        Text(letters[bit])
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .background(on ? Color.accentColor : Color(.tertiarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(names[bit])
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Bottom sheet with a wheel: Cancel · label · Type · Done.
struct NumberWheelSheet: View {
    let item: SettingItem
    let initial: Double?
    let onDone: (Double) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Double = 0
    @State private var typing = false
    @State private var typed = ""
    @State private var values: [Double] = []

    var body: some View {
        NavigationStack {
            Picker(item.label, selection: $selection) {
                ForEach(values, id: \.self) { v in
                    Text(item.format(v)).monospacedDigit().tag(v)
                }
            }
            .pickerStyle(.wheel)
            .labelsHidden()
            .navigationTitle(item.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItemGroup(placement: .confirmationAction) {
                    Button("Type") {
                        typed = SettingItem.clean(selection).formatted(.number.grouping(.never))
                        typing = true
                    }
                    Button("Done") {
                        onDone(SettingItem.clean(selection))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert(item.label, isPresented: $typing) {
                TextField(item.unit ?? "Value", text: $typed)
                    .keyboardType(.decimalPad)
                Button("Cancel", role: .cancel) {}
                Button("Done") {
                    let text = typed.replacingOccurrences(of: ",", with: ".")
                    if let v = Double(text) {
                        onDone(SettingItem.clean(item.clamp(v)))
                        dismiss()
                    } else {
                        typing = false
                    }
                }
            } message: {
                if let lo = item.min, let hi = item.max {
                    Text("\(item.format(lo)) – \(item.format(hi))")
                }
            }
        }
        .presentationDetents([.height(320)])
        .onAppear {
            values = item.wheelValues(current: initial)
            let start = initial ?? item.min ?? 0
            selection = values.min(by: { abs($0 - start) < abs($1 - start) }) ?? start
        }
    }
}
