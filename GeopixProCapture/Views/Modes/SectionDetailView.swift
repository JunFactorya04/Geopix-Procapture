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
        .navigationTitle(section?.title ?? "")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { StatusCluster() }
        }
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
            if isOpen {
                Section { TrailCard().plainListRow() }
                if box.sensorOn {
                    Section("Sensor · last 30 s") { SensorChart(detectCm: box.cfg["tl.det"]).plainListRow() }
                }
                Section("Last exposures") { ExposureChart(exposures: Exposure.list(box.trail?.arr("h"))).plainListRow() }
            } else {
                Section { HeadCard(section: section).plainListRow() }
            }
            SettingsSections(section: section)
        case "mb":
            MultiBoxSections(section: section)
            SettingsSections(section: section)
        case "tp":
            TimelapseSections(section: section)
            SettingsSections(section: section, hiddenKeys: ["tp.shots"], hiddenGroups: ["Bulb"])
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
