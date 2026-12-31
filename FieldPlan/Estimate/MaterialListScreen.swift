import SwiftUI
import FieldPlanCore

/// What to buy, rounded up to whole packages, with a box to tick in the aisle.
struct MaterialListScreen: View {
    let project: ProjectRecord
    let lines: [EstimateLine]
    @Binding var document: EstimateDocument
    @StateObject private var store = EstimateStore.shared

    var body: some View {
        let materials = MaterialList.compute(lines: lines, rules: store.book.rules)
        let debris = DebrisEstimate.compute(lines: lines)
        List {
            if materials.isEmpty {
                ContentUnavailableView(
                    "Nothing to Buy Yet", systemImage: "cart",
                    description: Text("Add work like paint, flooring or drywall to the estimate."))
            }
            if debris.cubicYards > 0 {
                Section("Trash") {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(debris.dumpster ?? "A pickup load or two").font(.body.weight(.medium))
                            Text("About \(String(format: "%.1f", debris.cubicYards)) cubic yards coming out")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "trash.fill").foregroundStyle(.brown)
                    }
                }
            }
            ForEach(Trade.allCases, id: \.self) { trade in
                let these = materials.filter { $0.trade == trade }
                if !these.isEmpty {
                    Section(trade.displayName) {
                        ForEach(these) { item in row(item) }
                    }
                }
            }
            if !materials.isEmpty {
                Section {
                    NavigationLink { PriceBookView() } label: {
                        Label("Change Coverage", systemImage: "slider.horizontal.3")
                    }
                } footer: {
                    Text("Counts come from the plan and the coverage in your price book. Check the label of the product you buy.")
                }
            }
        }
        .navigationTitle("Shopping List")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !materials.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: text(materials, debris: debris))
                }
            }
        }
    }

    private func row(_ item: MaterialLine) -> some View {
        let bought = document.bought.contains(item.id)
        return Button {
            if bought { document.bought.remove(item.id) } else { document.bought.insert(item.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: bought ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(bought ? Color.green : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.body.weight(.medium))
                        .strikethrough(bought)
                    if !item.how.isEmpty {
                        Text(item.how).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(item.quantityText)
                    .font(.body.weight(.semibold).monospacedDigit())
                    .multilineTextAlignment(.trailing)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .foregroundStyle(bought ? .secondary : .primary)
        .accessibilityAddTraits(bought ? .isSelected : [])
    }

    private func text(_ materials: [MaterialLine], debris: DebrisEstimate) -> String {
        var out = "\(project.name) — shopping list\n"
        for trade in Trade.allCases {
            let these = materials.filter { $0.trade == trade && !document.bought.contains($0.id) }
            guard !these.isEmpty else { continue }
            out += "\n\(trade.displayName.uppercased())\n"
            for item in these { out += "☐ \(item.quantityText)  \(item.name)\n" }
        }
        if let dumpster = debris.dumpster { out += "\nTRASH\n☐ \(dumpster)\n" }
        return out
    }
}
