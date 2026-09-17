import AmphoraKit
import SwiftUI

struct OverviewView: View {
    let model: AppModel

    var body: some View {
        Form {
            if let s = model.system {
                Section("This Mac") {
                    LabeledContent("Chip", value: s.cpuBrand ?? "—")
                    LabeledContent("Memory", value: "\(s.memoryGiB) GB")
                    LabeledContent("macOS", value: s.macOSVersion)
                    LabeledContent("Free disk", value: s.freeDiskBytes.map(Self.gib) ?? "—")
                    LabeledContent("Rosetta 2") {
                        StatusLabel(ok: s.rosettaInstalled, text: s.rosettaInstalled ? "Installed" : "Not installed")
                    }
                }
            } else {
                Section { ProgressView() }
            }

            if let doctor = model.doctor {
                let worth = doctor.checks.filter { $0.status != .ok }
                let fine = doctor.checks.filter { $0.status == .ok }
                Section("Checks") {
                    if worth.isEmpty {
                        Label("Nothing needs attention", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    ForEach(Array(worth.enumerated()), id: \.offset) { _, check in
                        Self.row(check)
                    }
                    // The passing ones are the long half of this list and the
                    // half nobody reads twice.
                    DisclosureGroup {
                        ForEach(Array(fine.enumerated()), id: \.offset) { _, check in
                            Self.row(check)
                        }
                    } label: {
                        Text("\(fine.count) fine")
                    }
                }

                if !doctor.recipes.isEmpty {
                    Section("Recipes") {
                        ForEach(Array(doctor.recipes.enumerated()), id: \.offset) { _, fit in
                            let problems = fit.checks.filter { $0.status != .ok }
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: problems.isEmpty ? "checkmark.seal" : "exclamationmark.triangle")
                                    .foregroundStyle(problems.isEmpty ? Color.green : Color.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: fit.gameName)
                                    Text(verbatim: problems.isEmpty
                                         ? fit.id
                                         : problems.map { "\($0.title): \($0.detail)" }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

        }
        .formStyle(.grouped)
        .navigationTitle("Overview")
        .overlay(alignment: .topTrailing) {
            if model.isRefreshing { ProgressView().padding() }
        }
    }

    static func gib(_ bytes: Int64) -> String {
        String(format: "%.0f GB", Double(bytes) / 1_073_741_824)
    }

    @ViewBuilder static func row(_ check: DoctorReport.Check) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon(check.status)).foregroundStyle(colour(check.status))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: check.title)
                Text(verbatim: check.detail).font(.caption).foregroundStyle(.secondary)
                if let fix = check.fix, check.status != .ok {
                    Text(verbatim: fix).font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    static func icon(_ status: DoctorReport.Status) -> String {
        switch status {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .missing: "xmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }

    static func colour(_ status: DoctorReport.Status) -> Color {
        switch status {
        case .ok: .green
        case .warning: .orange
        case .missing: .red
        case .unknown: .secondary
        }
    }
}

struct StatusLabel: View {
    let ok: Bool
    let text: LocalizedStringKey

    var body: some View {
        Label(text, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(ok ? .green : .orange)
    }
}
