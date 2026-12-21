import SwiftUI

/// Boxes page: search for boxes with Join hub on, add them, remove linked ones.
struct BoxesView: View {
    @Environment(BoxStore.self) private var store
    @State private var removeSlot: MemberInfo?

    var body: some View {
        let hub = store.hub
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Add a box").font(.headline)
                    Text("On the other box: CONNECT › Multi Box › Join hub ON (older firmware: CONNECT › Phone Link or Setting › Box Link), and stay on that screen. This page searches when it opens; press OK on that box after Add.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button {
                        store.act("bl.scan", box: 0)
                    } label: {
                        HStack(spacing: 8) {
                            if hub.scanning { ProgressView().controlSize(.small) }
                            Text(hub.scanning ? "Searching…" : "Search")
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .primaryActionStyle()
                    .disabled(hub.scanning || !store.isLive)
                }
                .padding(.vertical, 6)
            }

            Section("Found") {
                if hub.scanResults.isEmpty {
                    Text("Nothing found yet. Check Join hub is ON on that box and that it shows CONNECT › Multi Box (older firmware: CONNECT › Phone Link or Setting › Box Link).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(hub.scanResults) { found in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("GEOPIX-\(found.label)").font(.body.weight(.semibold))
                            Text("\(Fmt.modeName(found.mode)) · \(found.battery.map { "\($0)%" } ?? "--")")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Add") {
                            store.act("bl.add", Double(found.index), box: 0)
                            store.showToast("Press OK on box \(found.label)")
                        }
                        .secondaryActionStyle()
                        .disabled(!store.isLive)
                    }
                }
            }

            Section {
                if hub.members.isEmpty {
                    Text("No linked boxes yet").foregroundStyle(.secondary)
                }
                ForEach(hub.members) { m in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Box \(m.label)").font(.body.weight(.semibold))
                            Text(m.online ? "\(Fmt.modeName(m.mode)) · \(m.battery.map { "\($0)%" } ?? "--")" : "out of reach")
                                .font(.footnote).foregroundStyle(m.online ? Color.secondary : Color.red)
                        }
                        Spacer()
                        Button("Remove", role: .destructive) { removeSlot = m }
                            .secondaryActionStyle()
                            .tint(.red)
                            .disabled(!store.isLive)
                    }
                }
            } header: {
                Text("Linked boxes")
            } footer: {
                Text("Tap a box in the bar to control it. Tap it twice quickly and it beeps.")
            }
        }
        .listStyle(.insetGrouped)
        .animation(.snappy, value: hub.scanResults.count)
        .animation(.snappy, value: hub.members.count)
        .navigationTitle("Boxes")
        // Opening the page searches once by itself (Search stays for another try).
        .task {
            if store.isLive, !store.hub.scanning { store.act("bl.scan", box: 0) }
        }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { StatusCluster() } }
        .alert("Remove box \(removeSlot?.label ?? "")? It can be added again later.",
               isPresented: Binding(get: { removeSlot != nil }, set: { if !$0 { removeSlot = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { [slot = removeSlot?.slot] in
                if let slot { store.act("bl.del", Double(slot), box: 0) }
            }
        }
    }
}
