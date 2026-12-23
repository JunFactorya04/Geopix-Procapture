import SwiftUI

struct SectionDetailView: View {
    @Environment(BoxStore.self) private var store
    @Environment(Navigator.self) private var nav
    let sectionID: String

    var body: some View {
        let box = store.box
        let section = box.section(sectionID)
        List {
            BoxHeader { nav.show(.boxes) }
                .plainListRow()

            if store.current > 0 && !box.hasSnapshot {
                MemberStatusCard().plainListRow()
            } else if let section {
                content(section, box: box)
            } else if box.hasSnapshot {
                ContentUnavailableView("Not on this box", systemImage: "questionmark.square.dashed",
                                       description: Text("This box does not have this mode."))
                    .plainListRow()
            } else {
                HStack { Spacer(); ProgressView(); Spacer() }.plainListRow()
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .environment(\.defaultMinListRowHeight, 36)
        .contentMargins(.top, 4, for: .scrollContent)
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle(section?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        // Also when the box comes back or another one is chosen, and when Bulb is switched.
        .onChange(of: defaultsTrigger, initial: true) { applyDefaults() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { StatusCluster() }
        }
    }

    private var defaultsTrigger: String {
        "\(store.current)|\(store.currentIsConfirmed)|\(store.box.cfg["tp.bulb"] ?? 0)"
    }

    /// Values this page hides because the mode always needs them (see `ModeDefaults`).
    private func applyDefaults() {
        guard store.currentIsConfirmed else { return }
        let cfg = store.box.cfg
        let wanted: [(String, Double)]
        switch sectionID {
        case "tl": wanted = ModeDefaults.trail
        case "tp": wanted = ModeDefaults.timelapse(cfg)
        default: return
        }
        for (key, value) in ModeDefaults.changes(wanted, from: cfg) { store.set(key, value) }
    }

    @ViewBuilder
    private func content(_ section: BoxSection, box: BoxState) -> some View {
        let isOpen = section.mode == box.mode
        switch section.id {
        case "as":
            if isOpen {
                Section { AutoShootCard().plainListRow() }
            } else {
                Section { HeadCard(section: section).plainListRow() }
            }
            SettingsSections(section: section)
        case "tl":
            TrailSections(section: section)
        case "mb":
            MultiBoxSections(section: section)
            SettingsSections(section: section)
        case "tp":
            TimelapseSections(section: section)
            SettingsSections(section: section, hiddenKeys: ["tp.shots", "tp.pulse", "tp.g1", "tp.g1d"],
                             hiddenGroups: ["Bulb"], showsFirstTitle: false)
        case "tr":
            TriggerSections(section: section)
        case "ota":
            UpdateSections()
        default:
            Section { HeadCard(section: section).plainListRow() }
            SettingsSections(section: section)
        }
    }
}
