import AppKit
import SwiftUI
import UsageCore

extension PlanStyle {
    var color: Color {
        switch self {
        case .yearly: return Color(red: 0.55, green: 0.45, blue: 0.95)
        case .student: return Color(red: 0.25, green: 0.72, blue: 0.45)
        case .monthly: return Color(red: 0.25, green: 0.55, blue: 0.95)
        case .ending: return Color(red: 0.95, green: 0.55, blue: 0.2)
        case .drained: return Color.gray
        case .prepaid: return Color(red: 0.2, green: 0.68, blue: 0.7)
        case .limit: return Color(red: 0.6, green: 0.6, blue: 0.68)
        }
    }
    var title: String {
        switch self {
        case .yearly: return "Yearly plan"
        case .student: return "Free or discounted"
        case .monthly: return "Paid monthly"
        case .ending: return "Cancelled, ends"
        case .drained: return "Drained / out of use"
        case .prepaid: return "Prepaid"
        case .limit: return "Plan with limits"
        }
    }
}

/// Dates and countdowns as the view shows them, in local time.
enum CreditFormat {
    static func dayTime(_ date: Date, now: Date) -> String {
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: now)
        let day = sameYear ? date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            : date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
        return day + (dateOnly(date) ? "" : ", " + date.formatted(.dateTime.hour().minute()))
    }
    /// Dates entered by hand are days: they show no time.
    static func dateOnly(_ date: Date) -> Bool { Calendar.current.startOfDay(for: date) == date }
    static func day(_ date: Date) -> String { date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year()) }
    /// "in 3 days, 4 h", "in 5 months", "in 2 h 10 min", "passed".
    static func countdown(_ date: Date, now: Date) -> String {
        let ms = date.timeIntervalSince(now)
        if dateOnly(date), Calendar.current.isDate(date, inSameDayAs: now) { return "today" }
        guard ms > 0 else { return "passed" }
        let d = Int(ms / 86400), h = Int(ms.truncatingRemainder(dividingBy: 86400) / 3600), m = Int(ms.truncatingRemainder(dividingBy: 3600) / 60)
        if d >= 60 { return "in \(Int((Double(d) / 30.44).rounded())) months" }
        if d >= 1 { return "in \(d) day" + (d > 1 ? "s" : "") + (d < 7 ? ", \(h) h" : "") }
        return "in \(h) h \(m) min"
    }
}

/// The Subscriptions & Credits window.
struct SubscriptionsView: View {
    @ObservedObject var model: SubscriptionsModel
    @State private var editing: CreditAccount?
    @State private var editingDate: CreditAccount?
    var body: some View {
        let views = model.views
        let planner = model.planner
        let needs = planner.needsYou(views, settings: model.settings)
        let events = planner.calendarEvents(views, past: model.pastEvents)
        let tiles = planner.tiles(views)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let message = model.message {
                    HStack {
                        Text(message).font(.callout)
                        Spacer()
                        Button { model.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    }.padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
                }
                if !needs.isEmpty { needsBanner(needs, views: views) }
                if !tiles.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
                        ForEach(Array(tiles.enumerated()), id: \.offset) { _, tile in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(tile.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                Text(tile.value).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
                        }
                    }
                }
                CalendarSection(events: events, spans: planner.spans(views), now: model.now)
                ForEach([AccountGroup.active, .spare, .retired], id: \.self) { group in
                    let members = views.filter { $0.account.group == group }
                    if !members.isEmpty {
                        Text(group.title).font(.headline).padding(.top, 4)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                            ForEach(members, id: \.account.id) { v in
                                AccountCard(model: model, view: v, now: model.now,
                                            editDate: { editingDate = v.account }, edit: { editing = v.account })
                            }
                        }
                    }
                }
                Text("Keys are kept in your Keychain and sent only to each service's own API when refreshing. Times are local.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(20)
        }
        .frame(minWidth: 560, minHeight: 480)
        .sheet(item: $editing) { account in
            AccountEditor(model: model, original: account) { editing = nil }
        }
        .sheet(item: $editingDate) { account in
            ChangePlanDateSheet(account: account, model: model)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Subscriptions & credits").font(.title2.weight(.semibold))
                Text("When each account refills, ends or charges, and what is left.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.refresh(manual: true) } label: {
                Label(model.refreshing ? "Refreshing…" : "Refresh all", systemImage: "arrow.clockwise")
            }.disabled(model.refreshing)
            Menu {
                ForEach(CreditService.addable) { service in
                    Button(service.title) { editing = CreditAccount(service: service, label: service.title) }
                }
                Divider()
                Button("Import ElevenLabs Keys from .env Files…") { model.importEnvFiles() }
            } label: { Label("Add", systemImage: "plus") }.fixedSize()
            Menu {
                Toggle("Before Credits Are Lost (7, 2, 1 Days)", isOn: $model.settings.lossAlerts)
                Picker("Only When at Least", selection: $model.settings.minimumShare) {
                    ForEach([0.01, 0.05, 0.1, 0.25], id: \.self) { Text("\(Int($0 * 100))% of the Plan Is Left").tag($0) }
                }
                Toggle("Before a Charge (3 Days)", isOn: $model.settings.chargeAlerts)
                Toggle("Cancel Windows and Free Periods", isOn: $model.settings.cancelAlerts)
                Toggle("Low Prepaid Balance", isOn: $model.settings.lowBalanceAlerts)
                Toggle("After a Refill", isOn: $model.settings.refillAlerts)
                Toggle("Morning Summary", isOn: $model.settings.digest)
            } label: { Label("Notifications", systemImage: "bell") }.fixedSize()
        }
    }

    private func needsBanner(_ needs: [NeedsYou], views: [AccountView]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Needs you", systemImage: "exclamationmark.circle.fill").font(.headline).foregroundStyle(.orange)
            ForEach(needs) { item in
                HStack(alignment: .firstTextBaseline) {
                    Text("•")
                    Text(item.text).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let account = views.first(where: { $0.account.id == item.accountID })?.account {
                        Button(item.reason == .missing || item.reason == .keyFailed ? "Edit" : "Open") {
                            if item.reason == .missing || item.reason == .keyFailed { editing = account }
                            else if let url = account.service.billingURL { NSWorkspace.shared.open(url) }
                        }.controlSize(.small)
                    }
                }.font(.callout)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.35)))
    }

}

extension TimelineEvent.Kind {
    /// One colour per kind of event on the calendar.
    var color: Color {
        switch self {
        case .refill: return Color(red: 0.25, green: 0.72, blue: 0.45)
        case .planEnds: return Color(red: 0.95, green: 0.55, blue: 0.2)
        case .renewal, .charge: return Color(red: 0.25, green: 0.55, blue: 0.95)
        case .creditsExpire: return Color(red: 0.9, green: 0.3, blue: 0.3)
        case .cancelWindowOpens: return Color(red: 0.6, green: 0.45, blue: 0.95)
        case .freePeriodEnds: return Color(red: 0.9, green: 0.35, blue: 0.65)
        }
    }
    var legend: String {
        switch self {
        case .refill: return "Refill"
        case .planEnds: return "Plan ends / credits lost"
        case .renewal, .charge: return "Renewal or charge"
        case .creditsExpire: return "Credits expire"
        case .cancelWindowOpens: return "Cancel window opens"
        case .freePeriodEnds: return "Free period ends"
        }
    }
    static let legendOrder: [TimelineEvent.Kind] = [.refill, .planEnds, .renewal, .creditsExpire, .cancelWindowOpens, .freePeriodEnds]
}

/// "Coming up" as a month calendar: markers per day, cancel windows as bands, and the chosen day's events (or the
/// next five) below.
private struct CalendarSection: View {
    let events: [TimelineEvent]
    let spans: [TimelineSpan]
    let now: Date
    @State private var month = Calendar.current.startOfDay(for: Date())
    @State private var selected: Date?
    private let calendar = Calendar.current
    private static let bandColor = Color(red: 0.6, green: 0.45, blue: 0.95)

    var body: some View {
        let weeks = TimelineCalendar.month(month, events: events, spans: spans, now: now, calendar: calendar)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Coming up").font(.headline)
                Spacer()
                Button { step(-1) } label: { Image(systemName: "chevron.left") }.help("Previous month")
                Text(month.formatted(.dateTime.month(.wide).year())).font(.callout.weight(.semibold)).frame(minWidth: 130)
                Button { step(1) } label: { Image(systemName: "chevron.right") }.help("Next month")
                Button("Today") { month = calendar.startOfDay(for: now); selected = nil }
            }.buttonStyle(.borderless)
            HStack(spacing: 0) {
                ForEach(Array(MonthGrid.weekdaySymbols(calendar: calendar, short: true).enumerated()), id: \.offset) { _, symbol in
                    Text(symbol).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            VStack(spacing: 0) {
                ForEach(weeks) { week in
                    weekRow(week)
                    Divider().opacity(0.5)
                }
            }
            legend
            Divider()
            detail
        }.padding(12).background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
    }

    private func step(_ months: Int) {
        month = calendar.date(byAdding: .month, value: months, to: month) ?? month
        selected = nil
    }

    private func weekRow(_ week: CalendarWeek) -> some View {
        VStack(spacing: 2) {
            // A week without events stays short, so the weeks that matter get the room.
            let quiet = week.days.allSatisfy { $0.events.isEmpty }
            HStack(alignment: .top, spacing: 0) {
                ForEach(week.days) { day in dayCell(day, height: quiet ? 30 : 66) }
            }
            if week.lanes > 0 {
                GeometryReader { geometry in
                    let width = geometry.size.width / 7
                    ForEach(week.segments) { segment in
                        let left = width * CGFloat(segment.startColumn) + (segment.startsHere ? 3 : 0)
                        let right = width * CGFloat(segment.endColumn + 1) - (segment.endsHere ? 3 : 0)
                        UnevenBand(roundLeft: segment.startsHere, roundRight: segment.endsHere)
                            .fill(Self.bandColor.opacity(0.28))
                            .overlay(alignment: .leading) {
                                if segment.startsHere || segment.startColumn == 0 {
                                    Text(segment.title).font(.system(size: 9, weight: .medium)).lineLimit(1)
                                        .padding(.horizontal, 5)
                                }
                            }
                            .frame(width: max(4, right - left), height: 13)
                            .offset(x: left, y: CGFloat(segment.lane) * 15)
                            .help(segment.title + " · cancel in this period to keep it free")
                    }
                }.frame(height: CGFloat(week.lanes) * 15)
            }
        }.padding(.vertical, 3)
    }

    private func dayCell(_ day: CalendarDay, height: CGFloat) -> some View {
        let isSelected = selected == day.date
        return Button { selected = isSelected ? nil : day.date } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(calendar.component(.day, from: day.date))")
                    .font(.system(size: 11, weight: day.isToday ? .bold : .regular)).monospacedDigit()
                    .foregroundStyle(day.isToday ? Color.white : day.inMonth ? Color.primary : Color.secondary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(day.isToday ? Color.accentColor : .clear))
                ForEach(day.shown) { event in marker(event) }
                if day.overflow > 0 {
                    Text("+\(day.overflow)").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 3)
                }
                Spacer(minLength: 0)
            }
            .padding(3)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.accentColor.opacity(0.15) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : .clear))
            .contentShape(Rectangle())
            .opacity(day.isPast ? 0.45 : day.inMonth ? 1 : 0.7)
        }.buttonStyle(.plain)
            .help(day.events.map { $0.title }.joined(separator: "\n"))
            .accessibilityLabel(day.date.formatted(date: .complete, time: .omitted) + (day.events.isEmpty ? "" : ", \(day.events.count) events"))
    }

    private func marker(_ event: TimelineEvent) -> some View {
        let soon = TimelineCalendar.soon(event, now: now, calendar: calendar)
        return Text(event.account)
            .font(.system(size: 9, weight: soon ? .semibold : .medium)).lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 3).fill(event.kind.color.opacity(0.25)))
            .overlay(alignment: .leading) { Rectangle().fill(event.kind.color).frame(width: 2) }
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(soon ? Color.orange : .clear, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    private var legend: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(TimelineEvent.Kind.legendOrder, id: \.self) { kind in
                HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(kind.color).frame(width: 9, height: 9); Text(kind.legend) }
            }
            HStack(spacing: 4) { Capsule().fill(Self.bandColor.opacity(0.35)).frame(width: 18, height: 8); Text("Cancel window") }
            HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.orange).frame(width: 9, height: 9); Text("Within 7 days") }
        }.font(.caption2).foregroundStyle(.secondary)
    }

    /// The selected day's events, or the next five.
    @ViewBuilder private var detail: some View {
        let list = selected.map { TimelineCalendar.events(on: $0, in: events, calendar: calendar) } ?? TimelineCalendar.agenda(events, now: now, calendar: calendar)
        HStack {
            Text(selected.map { CreditFormat.day($0) } ?? "Next up").font(.subheadline.weight(.semibold))
            Spacer()
            if selected != nil { Button("Show next up") { selected = nil }.buttonStyle(.link).font(.caption) }
        }
        if list.isEmpty {
            Text(selected == nil ? "Nothing coming up." : "Nothing on this day.").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(list) { e in
            let soon = TimelineCalendar.soon(e, now: now, calendar: calendar)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(e.kind.color).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text(([e.service.title, selected == nil ? CreditFormat.dayTime(e.date, now: now)
                           : (CreditFormat.dateOnly(e.date) ? nil : e.date.formatted(.dateTime.hour().minute())),
                           e.charge.map { String(format: "$%.2f", $0) }, e.atRisk.flatMap { $0 > 0 ? (e.unit == "USD" ? String(format: "$%.2f", $0) : SubscriptionPlanner(now: now).amount($0, unit: e.unit ?? "credits")) + " at stake" : nil }]
                          .compactMap { $0 }).joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(CreditFormat.countdown(e.date, now: now)).font(.caption.weight(soon ? .semibold : .regular))
                    .foregroundStyle(soon ? Color.orange : Color.secondary)
            }.opacity(TimelineCalendar.over(e, now: now, calendar: calendar) ? 0.5 : 1)
        }
    }
}

/// A band whose ends are rounded only where the span starts or ends in that week row.
private struct UnevenBand: Shape {
    let roundLeft: Bool, roundRight: Bool
    func path(in rect: CGRect) -> Path {
        let r = min(rect.height / 2, 6)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + (roundLeft ? r : 0), y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - (roundRight ? r : 0), y: rect.minY))
        if roundRight { p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.midY), radius: r, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false) }
        else { p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY)) }
        p.addLine(to: CGPoint(x: rect.minX + (roundLeft ? r : 0), y: rect.maxY))
        if roundLeft { p.addArc(center: CGPoint(x: rect.minX + r, y: rect.midY), radius: r, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false) }
        else { p.addLine(to: CGPoint(x: rect.minX, y: rect.minY)) }
        p.closeSubpath()
        return p
    }
}

/// One account's card.
private struct AccountCard: View {
    @ObservedObject var model: SubscriptionsModel
    let view: AccountView
    let now: Date
    let editDate: () -> Void
    let edit: () -> Void
    var body: some View {
        let a = view.account
        let state = model.state(a.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(a.label).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if let rank = a.payerRank {
                    Text("pays \(Self.ordinal(rank))").font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(view.style.color.opacity(0.2)))
                }
            }
            Text(([a.service.title] + (view.tag.isEmpty ? [] : [view.tag])).joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            if let error = view.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            amount
            if !view.facts.isEmpty {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                    ForEach(Array(view.facts.enumerated()), id: \.offset) { _, fact in
                        GridRow {
                            Text(fact.label).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(([fact.date.map { CreditFormat.dayTime($0, now: now) }, fact.detail.isEmpty ? nil : fact.detail]
                                      .compactMap { $0 }).joined(separator: " · "))
                                if let date = fact.date {
                                    Text(CreditFormat.countdown(date, now: now)).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }.font(.caption)
            }
            ForEach(view.notes, id: \.self) { note in
                Text(note).font(.caption).fixedSize(horizontal: false, vertical: true)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(view.style.color.opacity(0.1)))
            }
            if !view.missing.isEmpty {
                Button(action: edit) {
                    Label("Add the " + view.missing.joined(separator: " and "), systemImage: "calendar.badge.plus")
                }.font(.caption).buttonStyle(.link)
                if view.missing.contains("API key") {
                    Text(a.service.keyHint).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let status = state.status { Text(status).font(.caption2).foregroundStyle(.orange) }
            HStack(spacing: 10) {
                Text(updated(state)).font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                if a.kind == .limitPlan || !a.service.readsKey {
                    Button(model.plan(of: a).0 == nil ? "Set Date" : "Change Date", action: editDate)
                        .font(.caption)
                }
                if a.service.readsKey && model.keys.contains(a.id) {
                    Button { model.refresh(manual: true, only: a.id) } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(state.refreshing).help("Refresh this account")
                }
                if let url = a.service.billingURL {
                    Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "safari") }.help("Open \(a.service.title) billing")
                }
                Button(action: edit) { Image(systemName: "pencil") }.help("Edit account")
            }.buttonStyle(.borderless)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .leading) { Rectangle().fill(view.style.color).frame(width: 4) }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.2)))
        .opacity(a.group == .retired ? 0.75 : 1)
    }

    @ViewBuilder private var amount: some View {
        if let left = view.left, let limit = view.limit, limit > 0 {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(model.planner.count(left)).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                Text("/ \(model.planner.count(limit)) \(view.unit) left").font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(view.style.color).frame(width: max(2, g.size.width * min(1, left / limit)))
                }
            }.frame(height: 5)
        } else if !view.balances.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                if let left = view.left, view.balances.count > 1 || view.balances.first?.isMoney == true {
                    Text(view.unit == "USD" ? model.planner.money(left) : model.planner.amount(left, unit: view.unit))
                        .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(view.lowBalance ? Color.orange : Color.primary)
                } else if let first = view.balances.first {
                    Text(model.planner.amount(first.amount, unit: first.unit))
                        .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                }
                if view.balances.count > 1 {
                    Text(view.balances.map { model.planner.amount($0.amount, unit: $0.unit) }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let asOf = view.balanceAsOf {
                    Text("Entered by hand, as of \(CreditFormat.day(asOf))").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func updated(_ state: CreditState) -> String {
        if state.refreshing { return "Refreshing…" }
        if let date = view.snapshot?.updatedAt, view.snapshot?.error == nil { return UsageFormatting.age(date, now: now) }
        if view.account.service.readsKey && !model.keys.contains(view.account.id) { return "No key yet" }
        return view.account.service.readsKey ? "Not read yet" : "Entered by hand"
    }

    static func ordinal(_ n: Int) -> String {
        let f = NumberFormatter(); f.numberStyle = .ordinal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

/// Adds or edits an account. The key goes straight to the Keychain and is never shown again.
private struct AccountEditor: View {
    @ObservedObject var model: SubscriptionsModel
    let original: CreditAccount
    let done: () -> Void
    @State private var a: CreditAccount
    @State private var key = ""
    @State private var codexPlan: String
    @State private var hasPlan: Bool
    @State private var plan: ManualPlanDate
    @State private var hasWindow: Bool
    @State private var window: CancelWindow
    @State private var hasExpiry: Bool
    @State private var hasBalance: Bool
    @State private var confirmDelete = false

    init(model: SubscriptionsModel, original: CreditAccount, done: @escaping () -> Void) {
        self.model = model; self.original = original; self.done = done
        _a = State(initialValue: original)
        _codexPlan = State(initialValue: model.codexPlanOverride(for: original))
        let current = model.plan(of: original).0
        _hasPlan = State(initialValue: current != nil)
        _plan = State(initialValue: current ?? ManualPlanDate(date: Calendar.current.startOfDay(for: Date()), cycle: .monthly))
        _hasWindow = State(initialValue: original.cancelWindow != nil)
        let opens = Calendar.current.startOfDay(for: Date())
        _window = State(initialValue: original.cancelWindow ?? CancelWindow(opens: opens, freeUntil: Calendar.current.date(byAdding: .month, value: 1, to: opens)!,
                                                                            costAfter: "$22 / month"))
        _hasExpiry = State(initialValue: original.balanceExpires != nil)
        _hasBalance = State(initialValue: original.manualBalance != nil)
    }

    private var isNew: Bool { !model.accounts.contains { $0.id == original.id } }
    private var linked: Bool { model.isLinked(original) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "Add \(a.service.title) account" : "Edit \(a.label)").font(.title3.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("Name", text: $a.label)
                    if a.service == .codex, model.source(of: a) != nil {
                        TextField("ChatGPT plan", text: $codexPlan, prompt: Text("Automatic"))
                            .help("Enter a plan such as Pro, or clear this field to use the plan ChatGPT reports.")
                    }
                    Picker("Shown under", selection: $a.group) {
                        ForEach(AccountGroup.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    TextField("Payer order (1 pays first)", value: $a.payerRank, format: .number)
                    if !linked {
                        Picker("Kind", selection: $a.kind) {
                            ForEach(CreditKind.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                }
                if a.service.readsKey {
                    Section("API key") {
                        HStack {
                            SecureField(model.keys.contains(a.id) ? "Saved in your Keychain · paste to replace" : a.service.keyHint, text: $key)
                            // Secure fields have no context menu, so this is the other way in besides ⌘V.
                            Button("Paste") {
                                if let text = NSPasteboard.general.string(forType: .string) {
                                    key = text.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            }.help("Paste the key from the clipboard")
                        }
                        if !key.isEmpty {
                            Text("Key entered · saved to your Keychain when you click Save").font(.caption).foregroundStyle(.secondary)
                        }
                        if model.keys.contains(a.id) && !isNew {
                            Button("Remove Key", role: .destructive) { model.removeKey(for: original) }
                        }
                    }
                }
                Section(linked ? "Renewal (shared with the usage card)" : "Renewal or end") {
                    Toggle("Has a renewal or end date", isOn: $hasPlan)
                    if hasPlan {
                        DatePicker("Date", selection: $plan.date, displayedComponents: .date)
                        Picker("Cycle", selection: $plan.cycle) {
                            ForEach(ManualPlanDate.Cycle.allCases, id: \.self) { Text($0.explanation).tag($0) }
                        }
                    }
                    TextField("Price per renewal", value: $a.price, format: .number)
                    Toggle("Ask for a date while none is known", isOn: $a.wantsPlanDate)
                }
                Section("Free period with a cancel window") {
                    Toggle("Has a free period to cancel in time", isOn: $hasWindow)
                    if hasWindow {
                        DatePicker("Cancel window opens", selection: $window.opens)
                        DatePicker("Free until (cancel before)", selection: $window.freeUntil)
                        TextField("Cost afterwards", text: $window.costAfter)
                    }
                }
                if a.kind == .prepaid || a.service == .codex || !a.service.readsKey {
                    Section("Balance") {
                        Toggle("Enter the balance by hand", isOn: $hasBalance)
                            .onChange(of: hasBalance) { on in if on && a.balanceAsOf == nil { a.balanceAsOf = Date() } }
                        if hasBalance {
                            TextField("Balance", value: $a.manualBalance, format: .number)
                            TextField("Unit", text: Binding(get: { a.balanceUnit ?? (a.kind == .prepaid ? "USD" : "credits") },
                                                            set: { a.balanceUnit = $0 }))
                            DatePicker("As of", selection: Binding(get: { a.balanceAsOf ?? Date() }, set: { a.balanceAsOf = $0 }),
                                       displayedComponents: .date)
                        }
                        Toggle("The whole balance expires", isOn: $hasExpiry)
                            .onChange(of: hasExpiry) { on in if on && a.balanceExpires == nil { a.balanceExpires = Date() } }
                        if hasExpiry {
                            DatePicker("Expires", selection: Binding(get: { a.balanceExpires ?? Date() }, set: { a.balanceExpires = $0 }))
                        }
                        TextField("Warn below (USD)", value: $a.lowBalance, format: .number)
                    }
                }
                if a.kind == .prepaid {
                    Section("Top-ups (each expires on its own date)") {
                        ForEach($a.topUps) { $topUp in
                            HStack {
                                TextField("Amount", value: $topUp.amount, format: .number).frame(width: 80)
                                DatePicker("Bought", selection: $topUp.purchased, displayedComponents: .date).labelsHidden()
                                Text("expires").foregroundStyle(.secondary)
                                DatePicker("Expires", selection: $topUp.expires, displayedComponents: .date).labelsHidden()
                                Button { a.topUps.removeAll { $0.id == topUp.id } } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                            }
                        }
                        Button("Add Top-Up (valid one year)") {
                            a.topUps.append(TopUp.oneYear(amount: 10, purchased: Calendar.current.startOfDay(for: Date())))
                        }
                    }
                }
                Section("Notes") { TextField("Shown on the card", text: Binding(get: { a.notes ?? "" }, set: { a.notes = $0.isEmpty ? nil : $0 })) }
            }.formStyle(.grouped)
            HStack {
                if !isNew && !linked {
                    Button("Delete Account", role: .destructive) { confirmDelete = true }
                }
                Spacer()
                Button("Cancel", role: .cancel, action: done).keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(a.label.trimmingCharacters(in: .whitespaces).isEmpty)
            }.padding(20)
        }
        .frame(width: 520, height: 640)
        .confirmationDialog("Delete \(original.label)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.remove(original); done() }
        } message: { Text("Its key is removed from the Keychain too.") }
    }

    private func save() {
        var account = a
        account.label = account.label.trimmingCharacters(in: .whitespaces)
        account.cancelWindow = hasWindow ? window : nil
        if !hasBalance { account.manualBalance = nil; account.balanceAsOf = nil; account.balanceUnit = nil }
        else if account.balanceAsOf == nil { account.balanceAsOf = Date() }
        if !hasExpiry { account.balanceExpires = nil }
        if !linked { account.plan = hasPlan ? plan : nil }
        model.save(account)
        if codexPlan != model.codexPlanOverride(for: original) {
            model.setCodexPlanOverride(codexPlan, for: account)
        }
        // A linked account's date lives with its usage card; ChatGPT's reported date stays unless changed here.
        if linked, (hasPlan ? plan : nil) != model.plan(of: original).0 { model.setPlan(hasPlan ? plan : nil, for: account) }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        key = ""
        if !trimmed.isEmpty { model.setKey(trimmed, for: account) } else { model.evaluate() }
        done()
    }
}

/// The window that holds the view; it follows the system's light or dark appearance.
@MainActor
final class SubscriptionsWindow {
    private var window: NSWindow?
    func show(_ model: SubscriptionsModel) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 780),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "Subscriptions & Credits"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SubscriptionsView(model: model))
            w.setFrameAutosaveName("SubscriptionsWindow")
            if !w.setFrameUsingName("SubscriptionsWindow") { w.center() }
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        model.refresh(manual: false)
    }
}
