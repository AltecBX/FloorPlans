import SwiftUI
import SwiftData
import FieldPlanCore

struct ProposalOptions {
    enum Detail: String, CaseIterable, Identifiable {
        case byRoom = "Price by room"
        case byTrade = "Price by trade"
        case total = "One total"
        case none = "Scope only, no prices"
        var id: String { rawValue }
    }
    var detail: Detail = .byRoom
    var showQuantities = true
    var includePlan = true
    var signatures = true
}

/// Turns the estimate into the page a client signs.
struct ProposalScreen: View {
    @Environment(\.modelContext) private var context
    let project: ProjectRecord
    let estimate: Estimate
    let levels: [LevelGeometry]
    @Binding var document: EstimateDocument

    @StateObject private var store = EstimateStore.shared
    @State private var options = ProposalOptions()
    @State private var pdfURL: URL? = nil
    @State private var showPreview = false
    @State private var errorMessage: String? = nil

    private var canPrice: Bool { estimate.isComplete || options.detail == .none }

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Total")
                    Spacer()
                    Text(Money.string(estimate.total)).font(.title3.weight(.bold)).monospacedDigit()
                }
                if !estimate.isComplete {
                    Label("\(estimate.unpriced.count) price\(estimate.unpriced.count == 1 ? " is" : "s are") still missing: \(estimate.unpriced.prefix(3).map(\.name).joined(separator: ", "))\(estimate.unpriced.count > 3 ? "…" : "")",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
                if project.clientName.isEmpty {
                    Label("No client name yet. Add it with Edit on the project page.", systemImage: "person.crop.circle.badge.questionmark")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
                if SettingsStore.shared.companyName.isEmpty {
                    Label("Add your company name and logo in Settings so they print at the top.", systemImage: "building.2")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            }
            Section("What the client sees") {
                Picker("Prices", selection: $options.detail) {
                    ForEach(ProposalOptions.Detail.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Quantities", isOn: $options.showQuantities)
                Toggle("Floor plan", isOn: $options.includePlan)
                Toggle("Signature lines", isOn: $options.signatures)
            }
            Section("Letter") {
                TextField("Proposal number", text: $document.proposalNumber)
                TextField("Opening words (optional)", text: $document.introduction, axis: .vertical)
                    .lineLimit(2...6)
                Stepper("Good for \(store.book.validDays) days", value: $store.book.validDays, in: 7...120, step: 1)
            }
            Section {
                ForEach($store.book.paymentSteps) { $step in
                    HStack {
                        TextField("When", text: $step.name)
                        NumberField(placeholder: "0", value: $step.percent.orBlank, suffix: "%").frame(width: 80)
                    }
                }
                .onDelete { store.book.paymentSteps.remove(atOffsets: $0) }
                Button {
                    let left = max(0, 100 - store.book.paymentSteps.reduce(0) { $0 + $1.percent })
                    let names = ["Deposit at signing", "Start of work", "Halfway", "Completion"]
                    let name = names[min(store.book.paymentSteps.count, names.count - 1)]
                    store.book.paymentSteps.append(PaymentStep(name: name, percent: left))
                } label: {
                    Label("Add a Payment", systemImage: "plus.circle")
                }
            } header: {
                Text("Payments")
            } footer: {
                let sum = store.book.paymentSteps.reduce(0) { $0 + $1.percent }
                if !store.book.paymentSteps.isEmpty && abs(sum - 100) > 0.01 {
                    Text("These add up to \(NumberField.string(sum))%. They need to make 100%.").foregroundStyle(.red)
                } else {
                    Text("Some states limit the deposit. Check yours.")
                }
            }
            Section("Not included") {
                TextField("Not included", text: $store.book.exclusions, axis: .vertical).lineLimit(3...8)
            }
            Section {
                TextField("Terms", text: $store.book.terms, axis: .vertical).lineLimit(3...10)
            } header: {
                Text("Terms")
            } footer: {
                Text("Your payments, exclusions and terms are remembered for the next proposal. Have a lawyer read them once.")
            }
            Section {
                Button(action: generate) {
                    Label(pdfURL == nil ? "Make the PDF" : "Make It Again", systemImage: "doc.richtext")
                        .frame(maxWidth: .infinity)
                }
                .font(.headline)
                .disabled(!canPrice || !paymentsAddUp)
                if let pdfURL {
                    Button { showPreview = true } label: { Label("Look at It", systemImage: "eye") }
                    ShareLink(item: pdfURL) { Label("Send It", systemImage: "square.and.arrow.up") }
                    if project.status != .proposalSent {
                        Button {
                            project.status = .proposalSent
                            project.updatedAt = Date()
                            do { try ProjectStore.shared.save(project, context) } catch { errorMessage = error.localizedDescription }
                        } label: {
                            Label("Mark as Sent", systemImage: "paperplane")
                        }
                    }
                }
            } footer: {
                if !canPrice { Text("Add the missing prices first, or choose “Scope only”.") }
            }
        }
        .navigationTitle("Proposal")
        .navigationBarTitleDisplayMode(.inline)
        .keyboardDone()
        .onAppear {
            if document.proposalNumber.isEmpty {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyyMMdd"
                document.proposalNumber = formatter.string(from: Date())
            }
        }
        .sheet(isPresented: $showPreview) {
            if let pdfURL { QuickLookPreview(url: pdfURL) }
        }
        .alert("The Proposal Was Not Made", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var paymentsAddUp: Bool {
        let steps = store.book.paymentSteps
        return steps.isEmpty || abs(steps.reduce(0) { $0 + $1.percent } - 100) < 0.01
    }

    private func generate() {
        do {
            let safe = project.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
            let url = ProjectStore.shared.exportsDir(project.id)
                .appendingPathComponent("\(safe.isEmpty ? "Project" : safe) Proposal.pdf")
            try ProposalBuilder.generate(
                project: project, estimate: estimate, levels: levels, document: document,
                book: store.book, options: options, outputURL: url)
            document.proposedAt = Date()
            document.proposedTotal = options.detail == .none ? nil : estimate.total
            pdfURL = url
            showPreview = true
        } catch {
            errorMessage = error.localizedDescription
            AppLog.export.error("Proposal failed: \(error.localizedDescription)")
        }
    }
}
