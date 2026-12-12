import SwiftUI

struct HomeView: View {
    @Environment(BoxStore.self) private var store
    @Environment(Navigator.self) private var nav
    @Environment(\.zoomNamespace) private var zoomNamespace

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                BoxHeader { nav.show(.boxes) }
                if store.current > 0 && !store.box.hasSnapshot {
                    MemberStatusCard()
                } else {
                    OnTheBoxRow()
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(visibleSections) { section in
                            NavigationLink(value: Route.section(section.id)) {
                                SectionCard(section: section)
                                    .zoomSource(id: section.id, in: zoomNamespace)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Control")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 8) {
                    BrandBadge(size: 26)
                    LinkPill()
                }
            }
            ToolbarItem(placement: .topBarTrailing) { StatusCluster() }
        }
    }

    private var visibleSections: [BoxSection] {
        store.box.sections.filter { !(store.current > 0 && $0.id == "ota") }
    }
}

/// "On the box": what is open on the box right now, with a home button to leave it.
struct OnTheBoxRow: View {
    @Environment(BoxStore.self) private var store
    @Environment(Navigator.self) private var nav
    @State private var confirmHome = false

    var body: some View {
        let box = store.box
        let open = box.openSection
        HStack(spacing: 12) {
            Button {
                if let open { nav.show(.section(open.id)) }
            } label: {
                HStack(spacing: 12) {
                    IconTile(symbol: open?.symbol ?? "house", color: open?.color ?? .gray, size: 40)
                        .symbolEffect(.bounce, value: box.mode)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("On the box").font(.footnote).foregroundStyle(.secondary)
                        Text(open?.title ?? Fmt.modeName(box.mode)).font(.headline)
                        if !extras.isEmpty {
                            Text(extras).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if box.mode != "MENU" {
                        Chip(text: box.running ? "Running" : "Open", tone: box.running ? .green : .blue)
                    } else {
                        Chip(text: "Idle")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if box.mode != "MENU" {
                Button {
                    if box.running { confirmHome = true } else { store.open(launch: -1) }
                } label: {
                    Image(systemName: "house")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .floatingGlass(in: Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to the main menu on the box")
                .disabled(!store.isLive)
            }
        }
        .padding(12)
        .card()
        .alert("Stop and go back to the main menu?", isPresented: $confirmHome) {
            Button("Cancel", role: .cancel) {}
            Button("Stop", role: .destructive) { store.open(launch: -1) }
        }
    }

    private var extras: String {
        let box = store.box
        var parts: [String] = []
        if box.shots > 0 { parts.append("\(box.shots) shots") }
        if let d = box.distance {
            parts.append(String(format: "%.2f m", d) + (box.hz.map { " · \($0) Hz" } ?? ""))
        }
        if box.bleTarget != "OFF" { parts.append("BLE \(box.bleTarget)" + (box.bleUp ? "" : "…")) }
        return parts.joined(separator: " · ")
    }
}

struct SectionCard: View {
    @Environment(BoxStore.self) private var store
    let section: BoxSection

    var body: some View {
        let box = store.box
        let isOpen = section.mode == box.mode
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                IconTile(symbol: section.symbol, color: section.color, size: 36)
                Spacer()
                if isOpen { Chip(text: box.running ? "Running" : "On box", tone: box.running ? .green : .blue) }
            }
            Text(section.title)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(box.summary(section.id) ?? " ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
        .card()
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isOpen ? Color.green : Color.clear, lineWidth: 2)
        )
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens \(section.title)")
    }
}
