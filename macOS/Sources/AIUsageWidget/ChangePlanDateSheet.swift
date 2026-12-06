import SwiftUI
import UsageCore

struct ChangePlanDateSheet: View {
    let account: CreditAccount
    @ObservedObject var model: SubscriptionsModel
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var cycle: ManualPlanDate.Cycle

    init(account: CreditAccount, model: SubscriptionsModel) {
        self.account = account
        self.model = model
        let current = model.plan(of: account).0
        _date = State(initialValue: Calendar.current.startOfDay(for: current?.date ?? Date()))
        _cycle = State(initialValue: current?.cycle ?? .monthly)
    }

    var body: some View {
        let current = model.plan(of: account)
        let canRestoreReportedDate = !current.reported && model.reportedPlanDate(for: account) != nil
        VStack(alignment: .leading, spacing: 12) {
            Text("Renewal or end date").font(.headline)
            DatePicker("Date", selection: $date, displayedComponents: .date)
                .datePickerStyle(.stepperField)
            DatePicker("Calendar", selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
            Picker("Cycle", selection: $cycle) {
                ForEach(ManualPlanDate.Cycle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(cycle.explanation).font(.caption).foregroundStyle(.secondary)
            HStack {
                if canRestoreReportedDate {
                    Button("Use Reported Date") { save(nil) }
                } else if current.0 != nil && !current.reported {
                    Button("Remove", role: .destructive) { save(nil) }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let calendar = Calendar.current
                    if current.reported, let reported = current.0, cycle == reported.cycle,
                       calendar.isDate(date, inSameDayAs: reported.date) {
                        dismiss()
                    } else {
                        save(ManualPlanDate(date: calendar.startOfDay(for: date), cycle: cycle))
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isLinked(account) && model.source(of: account) == nil)
            }
        }
        .padding(20)
        .frame(width: 350)
    }

    private func save(_ plan: ManualPlanDate?) {
        model.setPlan(plan, for: account)
        dismiss()
    }
}
