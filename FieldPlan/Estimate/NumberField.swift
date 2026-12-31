import SwiftUI

/// A number that may be blank. Blank means "not entered", which on a price is
/// very different from zero, so the two are never confused here.
struct NumberField: View {
    let placeholder: String
    @Binding var value: Double?
    var prefix: String = ""
    var suffix: String = ""

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            if !prefix.isEmpty && !text.isEmpty { Text(prefix).foregroundStyle(.secondary) }
            TextField(placeholder, text: $text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($focused)
                .onChange(of: text) { _, new in
                    guard focused else { return }
                    value = Self.parse(new)
                }
            if !suffix.isEmpty { Text(suffix).foregroundStyle(.secondary) }
        }
        .onAppear { text = Self.string(value) }
        .onChange(of: value) { _, new in
            if !focused { text = Self.string(new) }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { text = Self.string(value) }
        }
    }

    static func parse(_ text: String) -> Double? {
        let locale = Locale.current
        var cleaned = text.replacingOccurrences(of: locale.groupingSeparator ?? ",", with: "")
        cleaned = cleaned.replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
        guard let number = Double(cleaned.trimmingCharacters(in: .whitespaces)), number.isFinite, number >= 0 else { return nil }
        return number
    }

    static func string(_ value: Double?) -> String {
        guard let value else { return "" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: value)) ?? ""
    }
}

extension Binding where Value == Double {
    /// For numbers that are never blank: clearing the field means zero.
    var orBlank: Binding<Double?> {
        Binding<Double?>(get: { wrappedValue }, set: { wrappedValue = $0 ?? 0 })
    }
}

/// Closes the number pad, which has no return key of its own.
struct KeyboardDone: ViewModifier {
    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
                .fontWeight(.semibold)
            }
        }
    }
}

extension View {
    func keyboardDone() -> some View { modifier(KeyboardDone()) }
}
