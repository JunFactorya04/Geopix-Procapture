import SwiftUI

struct HomeView: View {
    @Environment(BoxStore.self) private var store
    @Environment(Navigator.self) private var nav
    @Environment(\.zoomNamespace) private var zoomNamespace

    /// Shooting first, in the order it is used; the box's own pages are small.
    private static let order = ["as", "tr", "tp", "tl", "mb"]
    private static let small = ["sw", "st", "ota"]
    private static let gap: CGFloat = 12, smallHeight: CGFloat = 80

    var body: some View {
        GeometryReader { page in
            ScrollView {
                VStack(spacing: Self.gap) {
                    BoxHeader { nav.show(.boxes) }
                    if store.current > 0 && !store.box.hasSnapshot {
                        MemberStatusCard()
                    } else {
                        OnTheBoxRow()
                        cards(room: page.size.height)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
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

    /// Everything on one screen: the big cards share what the header and the small ones leave.
    private func cards(room: CGFloat) -> some View {
        let all = visibleSections
        let big = Self.order.compactMap { id in all.first { $0.id == id } }
            + all.filter { !Self.order.contains($0.id) && !Self.small.contains($0.id) }
        let small = Self.small.compactMap { id in all.first { $0.id == id } }
        let rows = CGFloat((big.count + 2) / 2)
        // Box chips and "On the box" take about 150.
        let free = room - 150 - Self.smallHeight - Self.gap * (rows + 1)
        let height = min(max(free / max(rows, 1), 84), 116)
        let column = GridItem(.flexible(), spacing: Self.gap)
        return VStack(spacing: Self.gap) {
            LazyVGrid(columns: [column, column], spacing: Self.gap) {
                ForEach(big) { section in
                    link(section) { SectionCard(section: section, height: height) }
                }
                NavigationLink(value: Route.autoRamp) {
                    AutoRampAICard(height: height).zoomSource(id: "autoRamp", in: zoomNamespace)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: Self.gap) {
                ForEach(small) { section in
                    link(section) { SmallSectionCard(section: section, height: Self.smallHeight) }
                }
            }
        }
    }

    private func link<Card: View>(_ section: BoxSection, @ViewBuilder card: () -> Card) -> some View {
        NavigationLink(value: Route.section(section.id)) {
            card().zoomSource(id: section.id, in: zoomNamespace)
        }
        .buttonStyle(.plain)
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
        if box.shots > 0 { parts.append(box.shots == 1 ? "1 shot" : "\(box.shots) shots") }
        if let d = box.distance {
            parts.append(String(format: "%.2f m", d) + (box.hz.map { " · \($0) Hz" } ?? ""))
        }
        if box.bleActive { parts.append("BLE \(box.bleSummary)") }
        return parts.joined(separator: " · ")
    }
}

/// Icon and name in one line, what is set under it.
private struct ModeCard<Icon: View>: View {
    let title: String
    let summary: String
    let height: CGFloat
    @ViewBuilder var icon: Icon

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                icon
                Text(title).font(.headline).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
            }
            Text(summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .card()
    }
}

struct SectionCard: View {
    @Environment(BoxStore.self) private var store
    let section: BoxSection
    let height: CGFloat

    var body: some View {
        let box = store.box
        let isOpen = section.mode == box.mode
        ModeCard(title: section.title, summary: box.summary(section.id) ?? " ", height: height) {
            IconTile(symbol: section.symbol, color: section.color, size: 32)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isOpen ? (box.running ? Color.green : Color.blue) : Color.clear, lineWidth: 2)
        )
        .accessibilityElement(children: .combine)
        .accessibilityValue(isOpen ? (box.running ? "Running" : "On box") : "")
        .accessibilityHint("Opens \(section.title)")
    }
}

/// Sleep & Wake, Setting, Update.
struct SmallSectionCard: View {
    let section: BoxSection
    let height: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            IconTile(symbol: section.symbol, color: section.color, size: 32)
            Text(section.title).font(.footnote.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .card()
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens \(section.title)")
    }
}

struct AutoRampAICard: View {
    @Environment(CameraRig.self) private var rig
    let height: CGFloat

    var body: some View {
        let book = RampBook.shared, on = rig.ramps.contains(where: \.isOn)
        let tuned = book.tunings.isEmpty ? "Standard" : "Tuned"
        ModeCard(title: "Auto Ramp AI", summary: on ? "Running" : "\(tuned) · \(book.shoots.count) shoots", height: height) {
            Image(systemName: "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(LinearGradient(colors: [.orange, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 7.7, style: .continuous))
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Auto Ramp AI")
    }
}
