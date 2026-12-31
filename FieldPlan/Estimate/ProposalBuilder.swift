import UIKit
import FieldPlanCore

/// Draws the proposal: US Letter, black on white, one accent color, prices in
/// a column that adds up to the total to the cent.
@MainActor
enum ProposalBuilder {

    nonisolated static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    nonisolated static let margin: CGFloat = 54
    nonisolated static let bottom: CGFloat = 792 - 60

    private struct Ink {
        static let accent = UIColor(red: 0.11, green: 0.29, blue: 0.47, alpha: 1)
        static let quiet = UIColor(white: 0.38, alpha: 1)
        static let rule = UIColor(white: 0.82, alpha: 1)
        static let title = UIFont.systemFont(ofSize: 24, weight: .bold)
        static let company = UIFont.systemFont(ofSize: 16, weight: .bold)
        static let heading = UIFont.systemFont(ofSize: 12.5, weight: .bold)
        static let place = UIFont.systemFont(ofSize: 11.5, weight: .semibold)
        static let body = UIFont.systemFont(ofSize: 10.5)
        static let small = UIFont.systemFont(ofSize: 8.5)
        static let total = UIFont.systemFont(ofSize: 17, weight: .bold)
    }

    /// Walks down the page and starts a new one when it runs out.
    private final class Pen {
        let context: UIGraphicsPDFRendererContext
        let footer: String
        var y: CGFloat = 0
        var number = 0
        var width: CGFloat { ProposalBuilder.page.width - 2 * ProposalBuilder.margin }
        var left: CGFloat { ProposalBuilder.margin }
        var right: CGFloat { ProposalBuilder.page.width - ProposalBuilder.margin }

        init(context: UIGraphicsPDFRendererContext, footer: String) {
            self.context = context
            self.footer = footer
        }

        func newPage() {
            context.beginPage()
            number += 1
            y = ProposalBuilder.margin
            let label = attributed([footer, "Page \(number)"].filter { !$0.isEmpty }.joined(separator: "  ·  "), Ink.small, Ink.quiet)
            label.draw(at: CGPoint(x: (ProposalBuilder.page.width - label.size().width) / 2, y: ProposalBuilder.page.height - 34))
        }

        func need(_ height: CGFloat) {
            if y + height > ProposalBuilder.bottom { newPage() }
        }

        func attributed(_ text: String, _ font: UIFont, _ color: UIColor = .black, align: NSTextAlignment = .left) -> NSAttributedString {
            let style = NSMutableParagraphStyle()
            style.alignment = align
            style.lineSpacing = 1.5
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }

        func height(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
            ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
        }

        /// Paragraph text. Long terms break across pages a paragraph at a time.
        func write(_ string: String, _ font: UIFont, _ color: UIColor = .black, indent: CGFloat = 0, after: CGFloat = 4) {
            for part in string.components(separatedBy: "\n") {
                guard !part.trimmingCharacters(in: .whitespaces).isEmpty else { y += 5; continue }
                let text = attributed(part, font, color)
                let h = height(text, width: width - indent)
                need(h)
                text.draw(with: CGRect(x: left + indent, y: y, width: width - indent, height: h),
                          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                y += h + after
            }
        }

        func heading(_ string: String, keep: CGFloat = 40) {
            need(24 + keep)
            y += 12
            let text = attributed(string.uppercased(), Ink.heading, Ink.accent)
            text.draw(at: CGPoint(x: left, y: y))
            y += 18
            line(Ink.accent, 0.8)
            y += 7
        }

        func line(_ color: UIColor, _ thickness: CGFloat, from: CGFloat? = nil, to: CGFloat? = nil) {
            let cg = context.cgContext
            cg.setStrokeColor(color.cgColor)
            cg.setLineWidth(thickness)
            cg.move(to: CGPoint(x: from ?? left, y: y))
            cg.addLine(to: CGPoint(x: to ?? right, y: y))
            cg.strokePath()
        }

        /// A name on the left, an amount on the right.
        func row(_ name: String, _ amount: String?, font: UIFont, color: UIColor = .black, after: CGFloat = 4) {
            let price = attributed(amount ?? "", font, color)
            let room = width - (amount == nil ? 0 : price.size().width + 16)
            let text = attributed(name, font, color)
            let h = height(text, width: room)
            need(h)
            text.draw(with: CGRect(x: left, y: y, width: room, height: h),
                      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            if amount != nil { price.draw(at: CGPoint(x: right - price.size().width, y: y)) }
            y += h + after
        }
    }

    static func generate(
        project: ProjectRecord, estimate: Estimate, levels: [LevelGeometry], document: EstimateDocument,
        book: PriceBook, options: ProposalOptions, outputURL: URL
    ) throws {
        let settings = SettingsStore.shared
        let today = Date()
        let day: (Date) -> String = { $0.formatted(date: .long, time: .omitted) }
        let until = Calendar.current.date(byAdding: .day, value: book.validDays, to: today) ?? today
        let company = settings.companyName.isEmpty ? "" : settings.companyName
        let contact = [settings.companyPhone, settings.companyEmail, settings.companyWebsite].filter { !$0.isEmpty }
        let address = [project.address, project.unit].filter { !$0.isEmpty }.joined(separator: ", ")

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "\(project.name) — Proposal",
            kCGPDFContextAuthor as String: company,
        ]
        let formatter = settings.formatter
        let logo = settings.companyLogo
        let license = settings.companyLicense
        let clientName = project.clientName, clientPhone = project.clientPhone, clientEmail = project.clientEmail
        let projectName = project.name

        try UIGraphicsPDFRenderer(bounds: page, format: format).writePDF(to: outputURL) { context in
            let pen = Pen(context: context, footer: [company, "Proposal \(document.proposalNumber)"].filter { !$0.isEmpty }.joined(separator: "  ·  "))
            pen.newPage()

            // Letterhead
            var x = pen.left
            var letterheadBottom = pen.y
            if let logo, logo.size.width > 0, logo.size.height > 0 {
                let scale = min(120 / logo.size.width, 54 / logo.size.height)
                let size = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
                logo.draw(in: CGRect(origin: CGPoint(x: x, y: pen.y), size: size))
                x += size.width + 14
                letterheadBottom = max(letterheadBottom, pen.y + size.height)
            }
            var lineY = pen.y
            if !company.isEmpty {
                pen.attributed(company, Ink.company).draw(at: CGPoint(x: x, y: lineY))
                lineY += 21
            }
            for part in contact + (license.isEmpty ? [] : ["License \(license)"]) {
                pen.attributed(part, Ink.small, Ink.quiet).draw(at: CGPoint(x: x, y: lineY))
                lineY += 12
            }
            letterheadBottom = max(letterheadBottom, lineY)
            let title = pen.attributed("Proposal", Ink.title, Ink.accent)
            title.draw(at: CGPoint(x: pen.right - title.size().width, y: pen.y - 4))
            var metaY = pen.y + 28
            for part in ["No. \(document.proposalNumber)", day(today), "Good until \(day(until))"] {
                let text = pen.attributed(part, Ink.small, Ink.quiet)
                text.draw(at: CGPoint(x: pen.right - text.size().width, y: metaY))
                metaY += 12
            }
            pen.y = max(letterheadBottom, metaY) + 10
            pen.line(Ink.accent, 1.5)
            pen.y += 14

            // Who and where
            let half = pen.width / 2 - 10
            let who = [clientName.isEmpty ? "—" : clientName, clientPhone, clientEmail].filter { !$0.isEmpty }.joined(separator: "\n")
            let location = [projectName, address].filter { !$0.isEmpty }.joined(separator: "\n")
            pen.attributed("PREPARED FOR", Ink.small, Ink.quiet).draw(at: CGPoint(x: pen.left, y: pen.y))
            pen.attributed("PROJECT", Ink.small, Ink.quiet).draw(at: CGPoint(x: pen.left + half + 20, y: pen.y))
            pen.y += 13
            let a = pen.attributed(who, Ink.body), b = pen.attributed(location, Ink.body)
            let h = max(pen.height(a, width: half), pen.height(b, width: half))
            a.draw(with: CGRect(x: pen.left, y: pen.y, width: half, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            b.draw(with: CGRect(x: pen.left + half + 20, y: pen.y, width: half, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            pen.y += h + 8

            if !document.introduction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pen.y += 4
                pen.write(document.introduction, Ink.body, after: 6)
            }

            // Scope
            pen.heading("Scope of work")
            let prices = Dictionary(uniqueKeysWithValues: estimate.priceByPlace.map { ($0.place, $0.price) })
            for place in estimate.places {
                let lines = estimate.lines(in: place).filter { $0.quantity > 0 }
                guard !lines.isEmpty else { continue }
                pen.need(48)
                pen.y += 4
                pen.row(place, options.detail == .byRoom ? prices[place].map { Money.string($0) } : nil, font: Ink.place, after: 3)
                for line in lines {
                    let quantity = options.showQuantities && line.unit != .lumpSum && line.unit != .cubicYards ? " (\(line.quantityText))" : ""
                    pen.write("•  \(line.clientText)\(quantity)", Ink.body, indent: 10, after: 2)
                }
                pen.y += 4
            }

            if options.detail == .byTrade {
                pen.heading("Price by trade")
                for item in estimate.priceByTrade { pen.row(item.trade.displayName, Money.string(item.price), font: Ink.body) }
            }

            // Price
            if options.detail != .none {
                pen.need(56)
                pen.y += 10
                let box = CGRect(x: pen.left, y: pen.y, width: pen.width, height: 38)
                let cg = context.cgContext
                cg.setFillColor(UIColor(red: 0.93, green: 0.955, blue: 0.98, alpha: 1).cgColor)
                cg.fill(box)
                pen.attributed("Total", Ink.total, Ink.accent).draw(at: CGPoint(x: box.minX + 12, y: box.minY + 8))
                let total = pen.attributed(Money.string(estimate.total), Ink.total, Ink.accent)
                total.draw(at: CGPoint(x: box.maxX - 12 - total.size().width, y: box.minY + 8))
                pen.y = box.maxY + 8

                if !book.paymentSteps.isEmpty {
                    pen.heading("Payments")
                    for payment in Estimator.payments(book.paymentSteps, total: estimate.total) {
                        let name = payment.step.name.isEmpty ? "Payment" : payment.step.name
                        pen.row("\(name) (\(NumberField.string(payment.step.percent))%)", Money.string(payment.amount), font: Ink.body)
                    }
                }
            }

            if !book.exclusions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pen.heading("Not included")
                pen.write(book.exclusions, Ink.body)
            }
            if !book.terms.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Short terms stay on the page with the signatures under them.
                let height = pen.height(pen.attributed(book.terms, Ink.body), width: pen.width)
                pen.heading("Terms", keep: options.signatures && height < 260 ? height + 130 : 40)
                pen.write(book.terms, Ink.body)
            }

            if options.signatures {
                // Signatures never sit alone on a page away from their words.
                pen.heading("Agreed", keep: 96)
                pen.write("Signing below accepts this proposal\(options.detail == .none ? "" : " and its price") and allows the work to be scheduled.", Ink.body, after: 30)
                for (index, name) in [clientName.isEmpty ? "Client" : clientName, company.isEmpty ? "Contractor" : company].enumerated() {
                    let from = pen.left + CGFloat(index) * (half + 20)
                    pen.line(.black, 0.8, from: from, to: from + half)
                    pen.attributed("\(name)          Date", Ink.small, Ink.quiet).draw(at: CGPoint(x: from, y: pen.y + 4))
                }
                pen.y += 24
            }

            // Plans
            if options.includePlan {
                let hasChanges = levels.contains { level in
                    level.walls.contains { wall in wall.changeStatus != .existing || wall.openings.contains { $0.changeStatus != .existing } }
                        || level.fixtures.contains { $0.changeStatus != .existing }
                }
                for level in levels where !(level.walls.isEmpty && level.rooms.isEmpty) {
                    pen.newPage()
                    pen.heading("\(hasChanges ? "Proposed plan" : "Floor plan") — \(level.name)")
                    var plan = PlanGenerator.Options()
                    plan.mode = hasChanges ? .proposed : .existing
                    plan.formatter = formatter
                    plan.showDimensions = true
                    let scene = PlanGenerator.scene(for: level, options: plan)
                    PlanImageRenderer.draw(scene, in: context.cgContext, rect: CGRect(
                        x: pen.left, y: pen.y, width: pen.width, height: bottom - pen.y - 16))
                    pen.y = bottom - 12
                    pen.attributed("Not to scale. Verify dimensions on site before ordering.", Ink.small, Ink.quiet)
                        .draw(at: CGPoint(x: pen.left, y: pen.y))
                }
            }
        }
    }
}
