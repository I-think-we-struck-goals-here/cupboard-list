import SwiftUI

struct AnnualLeaveView: View {
    @ObservedObject var model: PlanningViewModel
    var isVisible: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var balancePerson: PlanningPerson?
    @State private var settingsContext: LeaveSettingsEditorContext?
    @State private var showsPast = false

    private var upcoming: [PlanningRecord] {
        model.bookingRecords.filter { record in
            if case .booking(let value) = record.payload { value.endDate == nil || value.endDate! >= model.today } else { false }
        }.sorted { sortDate($0) < sortDate($1) }
    }
    private var past: [PlanningRecord] {
        model.bookingRecords.filter { record in
            if case .booking(let value) = record.payload, let end = value.endDate { end < model.today } else { false }
        }.sorted { sortDate($0) > sortDate($1) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    PlanningIssueView(model: model)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("This leave year")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(CupboardTheme.secondaryText)
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(PlanningPerson.allCases) { person in
                                balanceCard(person)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        PlanningSectionTitle(title: "Coming up")
                        if upcoming.isEmpty {
                            Text("No time off booked yet.")
                                .font(.subheadline)
                                .foregroundStyle(CupboardTheme.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                                .cupboardCard()
                        } else { bookingGroup(upcoming) }
                    }
                    nextBankHoliday
                    VStack(spacing: 8) {
                        Button { withAnimation(.easeInOut(duration: 0.15)) { showsPast.toggle() } } label: {
                            HStack(spacing: 7) {
                                Image(systemName: showsPast ? "chevron.down" : "chevron.right").font(.caption2.bold())
                                Text("Past leave").font(.footnote.weight(.medium))
                                Spacer()
                            }
                            .foregroundStyle(CupboardTheme.secondaryText)
                            .frame(minHeight: 36)
                        }
                        .accessibilityValue(showsPast ? "Expanded" : "Collapsed")
                        if showsPast {
                            if past.isEmpty {
                                Text("No past leave recorded.").font(.footnote).foregroundStyle(CupboardTheme.secondaryText)
                            } else { bookingGroup(past) }
                        }
                    }
                }
                .padding(16)
                .padding(.bottom, 12)
            }
            .background(CupboardTheme.background)
            .navigationTitle("Leave")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CupboardTheme.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(PlanningPerson.allCases) { person in
                            Button("\(person.title)'s settings") { settingsContext = model.settingsContext(for: person) }
                        }
                    } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Leave settings")
                    .accessibilityIdentifier("leave-settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { model.beginBooking() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add time off")
                        .accessibilityIdentifier("add-leave")
                }
            }
            .sheet(item: $model.bookingEditor) { LeaveBookingEditorView(model: model, context: $0) }
            .sheet(item: $balancePerson) { LeaveBalanceView(model: model, person: $0) }
            .sheet(item: $settingsContext) { LeaveSettingsEditorView(model: model, context: $0) }
            .sheet(isPresented: Binding(get: { isVisible && model.showsConflicts }, set: { model.showsConflicts = $0 })) {
                PlanningConflictView(model: model)
            }
            .task(id: isVisible && scenePhase == .active) {
                if isVisible && scenePhase == .active { await model.startVisible() }
            }
            .refreshable { await model.synchronise() }
        }
        .tint(CupboardTheme.forest)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func balanceCard(_ person: PlanningPerson) -> some View {
        Button {
            if model.settings(for: person) == nil { settingsContext = model.settingsContext(for: person) }
            else { balancePerson = person }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(person.title).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(CupboardTheme.secondaryText)
                }
                if let balance = model.balance(for: person) {
                    Text(PlanningDay.number(balance.left))
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(balance.left < 0 ? CupboardTheme.low : CupboardTheme.forest)
                    Text("days left to book").font(.caption).foregroundStyle(CupboardTheme.secondaryText)
                    Divider().padding(.vertical, 5)
                    if let opening = balance.opening {
                        Text("Since \(PlanningDay.short(opening.asOf))")
                            .font(.caption2).foregroundStyle(CupboardTheme.secondaryText)
                    }
                    Text("\(PlanningDay.number(balance.taken)) taken · \(PlanningDay.number(balance.booked + balance.undated)) booked")
                        .font(.caption2)
                        .foregroundStyle(CupboardTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Resets \(PlanningDay.short(balance.year.next))")
                        .font(.caption2).foregroundStyle(CupboardTheme.secondaryText)
                    Text(balance.estimated ? "Estimated" : " ")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(CupboardTheme.warning)
                        .accessibilityHidden(!balance.estimated)
                } else {
                    Text("Set allowance")
                        .font(.headline)
                        .foregroundStyle(CupboardTheme.forest)
                        .padding(.vertical, 22)
                    Text("Add your leave settings")
                        .font(.caption)
                        .foregroundStyle(CupboardTheme.secondaryText)
                }
            }
            .foregroundStyle(CupboardTheme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(15)
            .cupboardCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(person.title) leave")
        .accessibilityValue(model.balance(for: person).map { PlanningDay.number($0.left) } ?? "Set allowance")
        .accessibilityIdentifier("leave-balance-\(person.rawValue)")
        .accessibilityHint("Show leave breakdown and other years")
    }

    private func bookingGroup(_ records: [PlanningRecord]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                if index > 0 { Divider().padding(.leading, 16) }
                if case .booking(let booking) = record.payload {
                    Button { model.beginBooking(record: record) } label: {
                        HStack(spacing: 11) {
                            dateTile(booking)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(booking.title.isEmpty ? "Time off" : booking.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(CupboardTheme.text)
                                Text(dateDescription(booking))
                                    .font(.caption).foregroundStyle(CupboardTheme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(booking.people.map(\.title).joined(separator: " & "))
                                    .font(.caption2).foregroundStyle(CupboardTheme.secondaryText)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(costDescription(booking)).font(.subheadline.weight(.semibold))
                                if booking.people.count > 1 { Text("each").font(.caption2).foregroundStyle(CupboardTheme.secondaryText) }
                                if booking.isUndated { Text("reserved").font(.caption2).foregroundStyle(CupboardTheme.secondaryText) }
                            }
                            .foregroundStyle(CupboardTheme.forest)
                        }
                        .padding(14)
                        .frame(minHeight: 84)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(booking.title.isEmpty ? "Time off" : booking.title), \(dateDescription(booking)), \(booking.people.map(\.title).joined(separator: " and ")), \(costDescription(booking)) days\(booking.people.count > 1 ? " each" : "")")
                    .accessibilityHint("Edit time off")
                }
            }
        }
        .cupboardCard()
    }

    private func dateTile(_ booking: LeaveBooking) -> some View {
        VStack(spacing: 2) {
            if let date = booking.startDate, let parsed = PlanningDay.date(date) {
                Text(parsed.formatted(.dateTime.month(.abbreviated)).uppercased()).font(.system(size: 10, weight: .semibold))
                Text(String(PlanningDay.calendar.component(.day, from: parsed))).font(.title3.weight(.semibold))
            } else {
                Image(systemName: "calendar").font(.body)
                Text("TBC").font(.system(size: 10, weight: .semibold))
            }
        }
        .foregroundStyle(CupboardTheme.forest)
        .frame(width: 43, height: 49)
        .background(CupboardTheme.forestLight.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }
    private var nextBankHoliday: some View {
        Group {
            if let settings = model.settings(for: .zac) ?? model.settings(for: .adiba),
               let next = model.holidays.next(region: settings.bankHolidayRegion, from: model.today) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "calendar.badge.checkmark").padding(.top, 2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Next bank holiday").font(.caption.weight(.semibold))
                        Text("\(PlanningDay.short(next.date)) · \(next.title)").font(.caption)
                        Text(settings.bankHolidayRegion.title).font(.caption2).foregroundStyle(CupboardTheme.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(CupboardTheme.forest)
                .padding(.horizontal, 3)
                .padding(.vertical, 4)
            }
        }
    }
    private func sortDate(_ record: PlanningRecord) -> String {
        if case .booking(let value) = record.payload { value.startDate ?? "9999" } else { "9999" }
    }
    private func dateDescription(_ booking: LeaveBooking) -> String {
        guard let start = booking.startDate, let end = booking.endDate else { return "Dates to decide" }
        let year = start.prefix(4) != end.prefix(4) || start.prefix(4) != model.today.prefix(4)
        if start == end { return PlanningDay.short(start, year: year) + (booking.halfDay ? " · half day" : "") }
        return "\(PlanningDay.short(start, year: year)) – \(PlanningDay.short(end, year: year))"
    }
    private func costDescription(_ booking: LeaveBooking) -> String {
        let costs = booking.people.compactMap { person -> (PlanningPerson, Double)? in
            guard let settings = model.settings(for: person) else { return nil }
            return (person, LeaveCalculator.cost(booking, settings: settings, holidays: model.holidays))
        }
        guard let first = costs.first else { return "Set up" }
        if costs.allSatisfy({ $0.1 == first.1 }) { return "\(PlanningDay.number(first.1))d" }
        return costs.map { "\($0.0.title) \(PlanningDay.number($0.1))d" }.joined(separator: "\n")
    }
}

private struct LeaveBalanceView: View {
    @ObservedObject var model: PlanningViewModel
    var person: PlanningPerson
    @Environment(\.dismiss) private var dismiss
    @State private var yearOffset = 0
    @State private var settingsContext: LeaveSettingsEditorContext?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let balance = model.balance(for: person, offset: yearOffset), let settings = model.settings(for: person) {
                        HStack {
                            Button { yearOffset -= 1 } label: { Image(systemName: "chevron.left").frame(width: 36, height: 44) }
                                .accessibilityLabel("Previous leave year")
                            Spacer(minLength: 0)
                            VStack(spacing: 4) {
                                Text("\(PlanningDay.short(balance.year.start, year: true))")
                                Text("to \(PlanningDay.short(balance.year.end, year: true))")
                            }.font(.caption.weight(.medium)).foregroundStyle(CupboardTheme.secondaryText)
                            Spacer(minLength: 0)
                            Button { yearOffset += 1 } label: { Image(systemName: "chevron.right").frame(width: 36, height: 44) }
                                .accessibilityLabel("Next leave year")
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(PlanningDay.number(balance.left))
                                .font(.system(size: 52, weight: .semibold, design: .rounded))
                                .foregroundStyle(balance.left < 0 ? CupboardTheme.low : CupboardTheme.forest)
                                .accessibilityIdentifier("leave-detail-balance")
                            Text("days left to book").font(.subheadline).foregroundStyle(CupboardTheme.secondaryText)
                        }
                        VStack(spacing: 0) {
                            if let opening = balance.opening {
                                breakdown("Remaining at \(PlanningDay.short(opening.asOf))", value: opening.days)
                                if let included = opening.bookedDaysIncluded, included > 0 {
                                    breakdown("Already-booked adjustment", value: included)
                                }
                                breakdown("Taken since then", value: -balance.taken)
                            } else {
                                breakdown(balance.allowance != settings.annualDays ? "This year's allowance" : "Annual allowance", value: balance.allowance)
                                breakdown("Taken", value: -balance.taken)
                            }
                            breakdown("Booked", value: -balance.booked)
                            if balance.undated > 0 { breakdown("Reserved, dates to decide", value: -balance.undated) }
                            if !settings.bankHolidaysExtra { breakdown("Bank holidays", value: -balance.bankHolidays) }
                            breakdown("Left to book", value: balance.left, emphasised: true)
                        }
                        .cupboardCard()
                        VStack(alignment: .leading, spacing: 10) {
                            if balance.estimated {
                                Label("Estimated balance", systemImage: "info.circle")
                                    .font(.footnote.weight(.medium)).foregroundStyle(CupboardTheme.warning)
                            }
                            if let opening = balance.opening {
                                if let included = opening.bookedDaysIncluded, included > 0 {
                                    Text("The confirmed \(PlanningDay.number(opening.days)) days remaining already deducts \(PlanningDay.number(included)) days booked below. The adjustment stops those days being deducted twice. Earlier leave is not recorded.")
                                } else {
                                    Text("Starts from \(PlanningDay.number(opening.days)) days remaining on \(PlanningDay.short(opening.asOf, year: true)), before the trips listed here. Earlier leave is not recorded.")
                                }
                            }
                            if balance.allowance != settings.annualDays {
                                Text("This year uses \(PlanningDay.number(balance.allowance)) days. The usual annual allowance is \(PlanningDay.number(settings.annualDays)).")
                            }
                            if let note = balance.allowanceNote, !note.isEmpty { Text(note) }
                            Text("\(settings.bankHolidayRegion.title) · Bank holidays \(settings.bankHolidaysExtra ? "on top" : "included"). No automatic carry-over.")
                            if let warning = balance.warning { Text(warning).foregroundStyle(CupboardTheme.warning) }
                        }
                        .font(.footnote)
                        .foregroundStyle(CupboardTheme.secondaryText)
                        Button("Edit leave settings") {
                            var context = model.settingsContext(for: person)
                            context.referenceDay = balance.year.start
                            settingsContext = context
                        }
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(20)
            }
            .background(CupboardTheme.background)
            .navigationTitle("\(person.title)'s leave")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $settingsContext) { LeaveSettingsEditorView(model: model, context: $0) }
        }
        .tint(CupboardTheme.forest)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
    private func breakdown(_ title: String, value: Double, emphasised: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer(minLength: 12)
                Text(PlanningDay.number(value)).fontWeight(emphasised ? .bold : .medium)
            }
            .font(.subheadline)
            .foregroundStyle(emphasised ? CupboardTheme.forest : CupboardTheme.text)
            .padding(15)
            if !emphasised { Divider().padding(.horizontal, 15) }
        }
    }
}
