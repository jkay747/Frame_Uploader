import SwiftUI

/// A "how often" picker: the usual choices, plus Custom… at the bottom, which lets the user type any
/// number of minutes, hours or days.
struct IntervalPicker: View {
    let title: String
    @Binding var minutes: Int
    /// The usual choices, in minutes. A 0 entry means "off" in pickers that allow it.
    let presets: [IntervalPreset]
    /// The longest custom interval, in minutes.
    var maximum = 10_080
    /// Shown under a custom interval, e.g. a caveat about what the device accepts.
    var customNote: String?

    @State private var customChosen = false
    @State private var amount = 1
    @State private var unit = IntervalUnit.minutes

    private static let customTag = -1

    private var isCustom: Bool {
        customChosen || !presets.contains { $0.minutes == minutes }
    }

    var body: some View {
        Picker(title, selection: Binding(
            get: { isCustom ? Self.customTag : minutes },
            set: { picked in
                if picked == Self.customTag {
                    customChosen = true
                    load(minutes > 0 ? minutes : 30)
                    apply()
                } else {
                    customChosen = false
                    minutes = picked
                }
            }
        )) {
            ForEach(presets) { preset in
                Text(preset.label).tag(preset.minutes)
            }
            Divider()
            Text(isCustom ? "Custom: \(IntervalUnit.describe(minutes))" : "Custom…").tag(Self.customTag)
        }
        .onAppear { if isCustom { load(minutes) } }
        if isCustom {
            LabeledContent("Every") {
                HStack(spacing: 6) {
                    TextField("Amount", value: $amount, format: .number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                        .onSubmit(apply)
                    Stepper("Amount", value: $amount, in: 1...unit.maximum(for: maximum))
                        .labelsHidden()
                    Picker("Unit", selection: $unit) {
                        ForEach(IntervalUnit.allCases) { Text($0.label(plural: amount != 1)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .onChange(of: amount) { _, _ in apply() }
            .onChange(of: unit) { _, _ in apply() }
            if let customNote {
                Text(customNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Shows a number of minutes in the largest whole unit (90 → 90 minutes, 120 → 2 hours).
    private func load(_ value: Int) {
        let value = max(value, 1)
        unit = IntervalUnit.allCases.last { value % $0.minutes == 0 } ?? .minutes
        amount = value / unit.minutes
    }

    private func apply() {
        let clamped = min(max(amount, 1), unit.maximum(for: maximum))
        if clamped != amount { amount = clamped }
        minutes = min(clamped * unit.minutes, maximum)
    }
}

struct IntervalPreset: Identifiable {
    let minutes: Int
    let label: String
    var id: Int { minutes }

    init(_ minutes: Int, _ label: String) {
        self.minutes = minutes
        self.label = label
    }
}

enum IntervalUnit: Int, CaseIterable, Identifiable {
    case minutes = 1
    case hours = 60
    case days = 1440

    var id: Int { rawValue }
    var minutes: Int { rawValue }

    func label(plural: Bool) -> String {
        switch self {
        case .minutes: return plural ? "minutes" : "minute"
        case .hours: return plural ? "hours" : "hour"
        case .days: return plural ? "days" : "day"
        }
    }

    func maximum(for limit: Int) -> Int { max(1, limit / minutes) }

    /// "45 minutes", "2 hours", "3 days".
    static func describe(_ minutes: Int) -> String {
        let (amount, unit) = largestUnit(minutes)
        switch unit {
        case .minutes: return String(localized: "\(amount) minutes")
        case .hours: return String(localized: "\(amount) hours")
        case .days: return String(localized: "\(amount) days")
        }
    }

    /// "every 45 minutes", "every hour", "every 3 days".
    static func describeEvery(_ minutes: Int) -> String {
        let (amount, unit) = largestUnit(minutes)
        switch unit {
        case .minutes: return amount == 1 ? String(localized: "every minute") : String(localized: "every \(amount) minutes")
        case .hours: return amount == 1 ? String(localized: "every hour") : String(localized: "every \(amount) hours")
        case .days: return amount == 1 ? String(localized: "every day") : String(localized: "every \(amount) days")
        }
    }

    private static func largestUnit(_ minutes: Int) -> (amount: Int, unit: IntervalUnit) {
        let minutes = max(minutes, 1)
        let unit = allCases.last { minutes % $0.minutes == 0 } ?? .minutes
        return (minutes / unit.minutes, unit)
    }
}
