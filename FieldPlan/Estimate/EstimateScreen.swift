import SwiftUI
import SwiftData
import FieldPlanCore

/// Prices a job from its plan. Pick the kind of job, type a price once for
/// each kind of work, and the total follows the drawing from then on.
struct EstimateScreen: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord

    @StateObject private var store = EstimateStore.shared
    @State private var document = EstimateDocument()
    @State private var levels: [LevelGeometry] = []
    @State private var snapshot: PlanSnapshot? = nil
    @State private var loaded = false
    @State private var sheet: EstimateSheet? = nil
    @State private var pendingPackage: JobPackage? = nil
    @State private var share: ShareFile? = nil
    @State private var errorMessage: String? = nil

    private enum EstimateSheet: Identifiable {
        case prices, line(EstimateLine), scope(RoomShape), money, custom
        var id: String {
            switch self {
            case .prices: return "prices"
            case .line(let line): return "line-\(line.key)"
            case .scope(let room): return "scope-\(room.id)"
            case .money: return "money"
            case .custom: return "custom"
            }
        }
    }

    private var rooms: [RoomShape] { levels.flatMap(\.rooms) }

    var body: some View {
        let estimate = Estimator.compute(document, levels: levels, book: store.book)
        List {
            if loaded && rooms.isEmpty {
                ContentUnavailableView(
                    "Scan First", systemImage: "camera.metering.matrix",
                    description: Text("The estimate reads its quantities from the plan. Scan or draw a room, then come back."))
            } else if loaded && !document.isStarted {
                packagePicker
            } else if loaded {
                totalSection(estimate)
                nextSection(estimate)
                ForEach(estimate.places, id: \.self) { place in
                    placeSection(place, estimate: estimate)
                }
                addSection
            }
        }
        .navigationTitle("Estimate")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if document.isStarted {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Menu("Change Job Type") {
                            ForEach(JobPackage.allCases) { package in
                                Button { pendingPackage = package } label: {
                                    Label(package.displayName, systemImage: package.systemImage)
                                }
                            }
                        }
                        Button { sheet = .money } label: { Label("Markup & Tax", systemImage: "percent") }
                        NavigationLink { PriceBookView() } label: { Label("My Price Book", systemImage: "book.closed") }
                        Button { exportCSV(estimate) } label: { Label("Export Spreadsheet", systemImage: "tablecells") }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Estimate options")
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: document) { _, new in
            if loaded { store.save(new, for: project.id) }
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .prices:
                MissingPricesView(lines: estimate.unpriced, document: $document)
            case .line(let line):
                LineEditorView(line: line, document: $document)
            case .scope(let room):
                RoomScopeView(room: room, levels: levels, document: $document)
            case .money:
                MarkupView(document: $document)
            case .custom:
                CustomLineView(rooms: rooms, document: $document)
            }
        }
        .sheet(item: $share) { ShareSheet(items: [$0.url]) }
        .confirmationDialog(
            "Start over as \(pendingPackage?.displayName ?? "")?",
            isPresented: Binding(get: { pendingPackage != nil }, set: { if !$0 { pendingPackage = nil } }),
            titleVisibility: .visible
        ) {
            Button("Replace the Checked Work", role: .destructive) {
                if let package = pendingPackage { document.apply(package, levels: levels) }
                pendingPackage = nil
            }
            Button("Cancel", role: .cancel) { pendingPackage = nil }
        } message: {
            Text("This changes which work is checked in every room. Your prices and any lines you added stay.")
        }
        .alert("Something Went Wrong", isPresented: Binding(
            get: { errorMessage != nil || store.problem != nil },
            set: { if !$0 { errorMessage = nil; store.problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? store.problem ?? "")
        }
    }

    // MARK: Sections

    private var packagePicker: some View {
        Section {
            let suggested = JobPackage(jobType: project.jobType)
            ForEach([suggested] + JobPackage.allCases.filter { $0 != suggested }) { package in
                Button {
                    document.apply(package, levels: levels)
                    if !document.isStarted { document.jobWork = [.cleaning] }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: package.systemImage)
                            .font(.title2)
                            .frame(width: 36)
                            .foregroundStyle(Color.accentColor)
                        Text(package.displayName).font(.headline)
                        Spacer()
                        if package == suggested {
                            Text("Suggested")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(minHeight: 48)
                }
                .foregroundStyle(.primary)
            }
        } header: {
            Text("What kind of job is it?")
        } footer: {
            Text("This checks the usual work in the right rooms, with quantities from your plan. You can change anything after.")
        }
    }

    private func totalSection(_ estimate: Estimate) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(estimate.isComplete ? "Job Total" : "Total So Far")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(Money.string(estimate.total))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text("From the plan “\(snapshot?.name ?? "")”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            if estimate.total > 0 {
                StatRow(label: "Labor", value: Money.string(estimate.laborCost))
                StatRow(label: "Material", value: Money.string(estimate.materialCost))
                if estimate.materialTax > 0 {
                    StatRow(label: "Sales tax on material", value: Money.string(estimate.materialTax))
                }
                if estimate.contingency > 0 {
                    StatRow(label: "Contingency (\(percent(estimate.contingencyPercent)))", value: Money.string(estimate.contingency))
                }
            }
            Button { sheet = .money } label: {
                StatRow(label: "Markup (\(percent(estimate.markupPercent)))",
                        value: estimate.markupPercent > 0 ? Money.string(estimate.markup) : "Set…")
            }
            .foregroundStyle(estimate.markupPercent > 0 ? Color.primary : Color.accentColor)
        } footer: {
            if estimate.markupPercent == 0 && estimate.total > 0 {
                Text("No markup is set, so this is your cost with no overhead or profit.")
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private func nextSection(_ estimate: Estimate) -> some View {
        Section {
            if !estimate.unpriced.isEmpty {
                Button { sheet = .prices } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Add \(estimate.unpriced.count) price\(estimate.unpriced.count == 1 ? "" : "s")")
                                .font(.headline)
                            Text("Type each one once. It is remembered for every job.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "dollarsign.circle.fill").foregroundStyle(.orange)
                    }
                }
                .foregroundStyle(.primary)
            }
            NavigationLink {
                MaterialListScreen(project: project, lines: estimate.lines, document: $document)
            } label: {
                Label("Shopping List", systemImage: "cart.fill")
            }
            if let snapshot {
                NavigationLink {
                    ProposalScreen(project: project, estimate: estimate, snapshot: snapshot, document: $document)
                } label: {
                    Label("Make a Proposal", systemImage: "signature")
                }
            }
        }
    }

    private func placeSection(_ place: String, estimate: Estimate) -> some View {
        let lines = estimate.lines(in: place)
        let room = lines.first?.roomID.flatMap { id in rooms.first { $0.id == id } }
        return Section {
            ForEach(lines) { line in
                Button { sheet = .line(line) } label: { EstimateLineRow(line: line) }
                    .foregroundStyle(.primary)
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Remove", role: .destructive) { remove(line) }
                    }
            }
            if let room {
                Button { sheet = .scope(room) } label: {
                    Label("Add or Remove Work", systemImage: "checklist")
                }
            }
        } header: {
            HStack {
                Text(place)
                Spacer()
                let cost = lines.reduce(0) { $0 + $1.cost }
                if cost > 0 { Text(Money.string(cost, cents: false)) }
            }
        }
    }

    private var addSection: some View {
        Section {
            let empty = rooms.filter { document.work(in: $0.id).isEmpty }
            if !empty.isEmpty {
                Menu {
                    ForEach(empty) { room in
                        Button(room.name) { sheet = .scope(room) }
                    }
                } label: {
                    Label("Add Work in Another Room", systemImage: "plus.square.on.square")
                }
            }
            Button { sheet = .custom } label: {
                Label("Add Your Own Line", systemImage: "plus.circle")
            }
        }
    }

    // MARK: Actions

    private func percent(_ value: Double) -> String { NumberField.string(value) + "%" }

    private func load() {
        do {
            let snapshot = try ProjectStore.shared.activeSnapshot(for: project, context: context)
            levels = snapshot.levels.sorted { $0.storyIndex < $1.storyIndex }
            self.snapshot = snapshot
            if !loaded { document = store.document(for: project.id) }
            loaded = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ line: EstimateLine) {
        document.remove(line)
    }

    private func exportCSV(_ estimate: Estimate) {
        let csv = EstimateCSV.make(estimate)
        let url = ProjectStore.shared.exportsDir(project.id).appendingPathComponent("Estimate.csv")
        do {
            try Data(csv.utf8).write(to: url, options: .atomic)
            share = ShareFile(url: url)
        } catch {
            errorMessage = "The spreadsheet could not be saved: \(error.localizedDescription)"
        }
    }
}

extension EstimateDocument {
    /// Takes a line out of the job, whichever kind it is.
    mutating func remove(_ line: EstimateLine) {
        if let id = line.customID {
            customLines.removeAll { $0.id == id }
        } else if let kind = line.kind {
            if let room = line.roomID {
                set(kind, in: room, to: false)
            } else if jobWork.contains(kind) {
                jobWork.remove(kind)
            } else {
                skippedPlanWork.insert(kind)
            }
        }
        overrides[line.key] = nil
    }
}

struct EstimateLineRow: View {
    let line: EstimateLine

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(line.name).font(.body.weight(.medium))
                HStack(spacing: 4) {
                    Text(line.quantityText)
                    if line.isQuantityTyped {
                        Text("· typed").foregroundStyle(.blue)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if line.needsPrice {
                Text("Add price")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            } else {
                Text(Money.string(line.cost))
                    .font(.body.monospacedDigit())
            }
        }
    }
}

// MARK: - Prices

/// Every kind of work in the job with no price yet, on one screen.
struct MissingPricesView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = EstimateStore.shared
    /// Taken once: a row must not vanish the moment its first digit is typed.
    @State private var lines: [EstimateLine]
    @Binding var document: EstimateDocument

    init(lines: [EstimateLine], document: Binding<EstimateDocument>) {
        _lines = State(initialValue: lines)
        _document = document
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("What do you charge? Fill in labor, material or both. Type 0 for work you include at no charge.")
                        .font(.subheadline)
                }
                ForEach(Trade.allCases, id: \.self) { trade in
                    let these = lines.filter { $0.trade == trade }
                    if !these.isEmpty {
                        Section(trade.displayName) {
                            ForEach(these) { line in
                                if let kind = line.kind {
                                    PriceRow(name: line.name, unit: line.unit, price: $store.book[kind])
                                } else if let id = line.customID,
                                          let index = document.customLines.firstIndex(where: { $0.id == id }) {
                                    PriceRow(name: line.name, unit: line.unit, price: $document.customLines[index].price)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Your Prices")
            .navigationBarTitleDisplayMode(.inline)
            .keyboardDone()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

struct PriceRow: View {
    let name: String
    let unit: WorkUnit
    @Binding var price: UnitPrice

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(name).font(.body.weight(.medium))
                Spacer()
                Text(unit == .lumpSum ? "for the job" : "per \(unit.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                field("Labor", value: $price.labor)
                field("Material", value: $price.material)
            }
        }
        .padding(.vertical, 4)
    }

    private func field(_ label: String, value: Binding<Double?>) -> some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(.secondary)
            NumberField(placeholder: "—", value: value, prefix: "$")
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemFill)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name), \(label.lowercased())")
    }
}

/// Prices, terms and coverage used on every job.
struct PriceBookView: View {
    @StateObject private var store = EstimateStore.shared
    @State private var search = ""

    var body: some View {
        Form {
            ForEach(Trade.allCases, id: \.self) { trade in
                let kinds = WorkKind.allCases.filter {
                    $0.trade == trade && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search))
                }
                if !kinds.isEmpty {
                    Section(trade.displayName) {
                        ForEach(kinds, id: \.self) { kind in
                            PriceRow(name: kind.name, unit: kind.unit, price: $store.book[kind])
                        }
                    }
                }
            }
            if search.isEmpty {
                Section {
                    rule("Markup", $store.book.markupPercent, "%")
                    rule("Contingency", $store.book.contingencyPercent, "%")
                    rule("Sales tax on material", $store.book.materialTaxPercent, "%")
                } header: {
                    Text("Every Job")
                } footer: {
                    Text("Markup is your overhead and profit, added on top of everything else. A 25% markup leaves a 20% margin.")
                }
                Section {
                    rule("Paint, one gallon", $store.book.rules.paintCoverage, "sq ft")
                    rule("Coats", $store.book.rules.paintCoats, "")
                    rule("Drywall sheet", $store.book.rules.drywallSheet, "sq ft")
                    rule("Flooring box", $store.book.rules.flooringBox, "sq ft")
                    rule("Tile box", $store.book.rules.tileBox, "sq ft")
                    rule("Thinset, one bag", $store.book.rules.thinsetBag, "sq ft")
                    rule("Trim stick", $store.book.rules.trimStick, "ft")
                    rule("Self-leveler, one bag", $store.book.rules.levelerBag, "sq ft")
                } header: {
                    Text("Shopping List Coverage")
                } footer: {
                    Text("Read these off the product you buy. The shopping list divides by them and rounds up.")
                }
            }
        }
        .searchable(text: $search, prompt: "Find work")
        .navigationTitle("My Price Book")
        .navigationBarTitleDisplayMode(.inline)
        .keyboardDone()
    }

    private func rule(_ name: String, _ value: Binding<Double>, _ unit: String) -> some View {
        HStack {
            Text(name)
            Spacer()
            NumberField(placeholder: "0", value: value.orBlank, suffix: unit)
                .frame(maxWidth: 130)
        }
    }
}

struct MarkupView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = EstimateStore.shared
    @Binding var document: EstimateDocument

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row("Markup", job: $document.markupPercent, book: $store.book.markupPercent)
                    row("Contingency", job: $document.contingencyPercent, book: $store.book.contingencyPercent)
                    row("Sales tax on material", job: $document.materialTaxPercent, book: $store.book.materialTaxPercent)
                } header: {
                    HStack {
                        Text("")
                        Spacer()
                        Text("This job").frame(width: 80, alignment: .trailing)
                        Text("Every job").frame(width: 80, alignment: .trailing)
                    }
                } footer: {
                    Text("Leave “This job” blank to use the same number as every other job. Markup is your overhead and profit; a 25% markup leaves a 20% margin.")
                }
            }
            .navigationTitle("Markup & Tax")
            .navigationBarTitleDisplayMode(.inline)
            .keyboardDone()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ name: String, job: Binding<Double?>, book: Binding<Double>) -> some View {
        HStack {
            Text(name)
            Spacer()
            NumberField(placeholder: "—", value: job, suffix: "%").frame(width: 80)
            NumberField(placeholder: "0", value: book.orBlank, suffix: "%").frame(width: 80)
        }
    }
}

// MARK: - One line

struct LineEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = EstimateStore.shared
    let line: EstimateLine
    @Binding var document: EstimateDocument

    @State private var quantity: Double?
    @State private var waste: Double?
    @State private var price: UnitPrice
    @State private var name: String
    @State private var thisJobOnly: Bool

    init(line: EstimateLine, document: Binding<EstimateDocument>) {
        self.line = line
        _document = document
        _quantity = State(initialValue: line.isQuantityTyped || line.kind == nil ? line.quantity : nil)
        _waste = State(initialValue: line.wastePercent)
        _price = State(initialValue: line.price)
        _name = State(initialValue: line.name)
        _thisJobOnly = State(initialValue: line.isPriceFromJob)
    }

    var body: some View {
        NavigationStack {
            Form {
                if line.kind == nil {
                    Section("Name") { TextField("What is it?", text: $name) }
                }
                if line.unit != .lumpSum || line.kind == nil {
                    Section {
                        if let plan = line.planQuantity {
                            StatRow(label: "From the plan", value: planText(plan))
                        }
                        HStack {
                            Text(line.planQuantity == nil ? "How much" : "Use instead")
                            NumberField(placeholder: line.planQuantity == nil ? "1" : "Plan", value: $quantity,
                                        suffix: line.unit.displayName)
                        }
                        if line.kind != nil && line.unit != .each && line.unit != .cubicYards {
                            HStack {
                                Text("Extra material for waste")
                                NumberField(placeholder: "0", value: $waste, suffix: "%")
                            }
                        }
                    } header: {
                        Text("Quantity")
                    } footer: {
                        if line.kind != nil { Text("\(line.how). It follows the plan unless you type your own.") }
                    }
                }
                Section {
                    PriceRow(name: "Price", unit: line.unit, price: $price)
                    if line.kind != nil {
                        Toggle("This job only", isOn: $thisJobOnly)
                    }
                } footer: {
                    if line.kind != nil {
                        Text(thisJobOnly ? "Your price book stays as it is." : "Saved in your price book for every job.")
                    }
                }
                Section {
                    Button("Remove From This Job", role: .destructive) {
                        document.remove(line)
                        dismiss()
                    }
                }
            }
            .navigationTitle(line.name)
            .navigationBarTitleDisplayMode(.inline)
            .keyboardDone()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
            }
        }
    }

    private func planText(_ value: Double) -> String {
        var copy = line
        copy.quantity = value
        return copy.quantityText
    }

    private func save() {
        if let id = line.customID, let index = document.customLines.firstIndex(where: { $0.id == id }) {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { document.customLines[index].name = trimmed }
            document.customLines[index].quantity = quantity ?? 1
            document.customLines[index].price = price
        } else if let kind = line.kind {
            var change = document.overrides[line.key] ?? LineOverride()
            change.quantity = quantity
            change.wastePercent = waste == kind.defaultWastePercent ? nil : (waste ?? 0)
            if thisJobOnly {
                change.price = price
            } else {
                change.price = nil
                store.book[kind] = price
            }
            document.overrides[line.key] = change.isEmpty ? nil : change
        }
        dismiss()
    }
}

struct CustomLineView: View {
    @Environment(\.dismiss) private var dismiss
    let rooms: [RoomShape]
    @Binding var document: EstimateDocument
    @State private var line = CustomLine(name: "")
    @State private var quantity: Double? = 1

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What is it? (Move radiator)", text: $line.name)
                    Picker("Where", selection: $line.roomID) {
                        Text("Whole job").tag(UUID?.none)
                        ForEach(rooms) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    Picker("Priced", selection: $line.unit) {
                        Text("One price").tag(WorkUnit.lumpSum)
                        Text("Each").tag(WorkUnit.each)
                        Text("Per sq ft").tag(WorkUnit.squareFeet)
                        Text("Per linear ft").tag(WorkUnit.linearFeet)
                    }
                    if line.unit != .lumpSum {
                        HStack {
                            Text("How much")
                            NumberField(placeholder: "1", value: $quantity, suffix: line.unit.displayName)
                        }
                    }
                }
                Section { PriceRow(name: "Price", unit: line.unit, price: $line.price) }
            }
            .navigationTitle("Your Own Line")
            .navigationBarTitleDisplayMode(.inline)
            .keyboardDone()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        var new = line
                        new.name = line.name.trimmingCharacters(in: .whitespaces)
                        new.quantity = line.unit == .lumpSum ? 1 : (quantity ?? 1)
                        document.customLines.append(new)
                        dismiss()
                    }
                    .disabled(line.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - Scope

/// Everything that could be done in one room, with its quantity.
struct RoomScopeView: View {
    @Environment(\.dismiss) private var dismiss
    let room: RoomShape
    let levels: [LevelGeometry]
    @Binding var document: EstimateDocument

    var body: some View {
        let measure = WorkQuantities.measures(levels: levels).first { $0.measure.room.id == room.id }?.measure
        NavigationStack {
            List {
                ForEach(Trade.allCases, id: \.self) { trade in
                    let kinds = WorkKind.kinds(from: .room).filter { $0.trade == trade }
                    if !kinds.isEmpty {
                        Section(trade.displayName) {
                            ForEach(kinds, id: \.self) { kind in
                                row(kind, quantity: measure?.quantity(of: kind))
                            }
                        }
                    }
                }
            }
            .navigationTitle(room.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func row(_ kind: WorkKind, quantity: WorkQuantity?) -> some View {
        let isOn = document.work(in: room.id).contains(kind)
        return Button {
            document.set(kind, in: room.id, to: !isOn)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.name)
                    Text(quantity.map { "\(Int($0.value.rounded())) \(kind.unit.displayName)" } ?? "None on the plan")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The estimate as a spreadsheet: numbers in number cells, units beside them.
enum EstimateCSV {
    static func make(_ estimate: Estimate) -> String {
        func n(_ value: Double) -> String { String(format: "%.2f", value) }
        // The byte-order mark is what makes Excel read the file as UTF-8.
        var out = "\u{FEFF}" + CSVExporter.row([
            "Place", "Trade", "Work", "Quantity", "Unit", "Waste %", "Order Quantity",
            "Labor $/unit", "Material $/unit", "Labor $", "Material $", "Cost $", "How It Was Figured",
        ])
        for line in estimate.lines {
            out += CSVExporter.row([
                line.place, line.trade.displayName, line.name, n(line.quantity), line.unit.displayName,
                n(line.wastePercent), n(line.orderQuantity),
                line.price.labor.map(n) ?? "", line.price.material.map(n) ?? "",
                n(line.laborCost), n(line.materialCost), n(line.cost), line.how,
            ])
        }
        func total(_ name: String, _ value: Double) {
            out += CSVExporter.row([name, "", "", "", "", "", "", "", "", "", "", n(value), ""])
        }
        total("Labor", estimate.laborCost)
        total("Material", estimate.materialCost)
        total("Sales tax on material", estimate.materialTax)
        total("Contingency", estimate.contingency)
        total("Markup", estimate.markup)
        total("TOTAL", estimate.total)
        return out
    }
}
