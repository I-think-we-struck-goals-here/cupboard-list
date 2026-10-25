import SwiftUI

struct LeaveBookingEditorView: View {
    @ObservedObject var model: PlanningViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LeaveBookingEditorContext
    @State private var who: String
    @State private var datesDecided: Bool
    @State private var start: Date
    @State private var end: Date
    @State private var reservedDays: Double
    @State private var reservedYearStart: String
    @State private var error: String?
    @State private var isSaving = false
    @State private var confirmsDelete = false

    init(model: PlanningViewModel, context: LeaveBookingEditorContext) {
        self.model = model
        _draft = State(initialValue: context)
        let person = context.value.people.first ?? .zac
        _who = State(initialValue: context.value.people.count > 1 ? "both" : person.rawValue)
        _datesDecided = State(initialValue: !context.value.isUndated)
        _start = State(initialValue: PlanningDay.date(context.value.startDate ?? model.today) ?? Date())
        _end = State(initialValue: PlanningDay.date(context.value.endDate ?? model.today) ?? Date())
        _reservedDays = State(initialValue: context.value.reservedDays ?? 1)
        let settings = model.settings(for: person) ?? .empty(for: person)
        _reservedYearStart = State(initialValue: context.value.reservedYearStart ?? LeaveYear.containing(model.today, settings: settings).start)
    }

    private var people: [PlanningPerson] { who == "both" ? [.zac, .adiba] : [PlanningPerson(rawValue: who) ?? .zac] }
    private var preview: LeaveBooking {
        LeaveBooking(title: draft.value.title, people: people,
                     startDate: datesDecided ? PlanningDay.key(start) : nil,
                     endDate: datesDecided ? PlanningDay.key(draft.value.halfDay ? start : end) : nil,
                     halfDay: datesDecided && draft.value.halfDay,
                     reservedDays: datesDecided ? nil : reservedDays,
                     reservedYearStart: datesDecided ? nil : reservedYearStart)
    }
    private var yearOptions: [String] {
        let person = people.first ?? .zac
        let settings = model.settings(for: person) ?? .empty(for: person)
        return Array(Set((-1...2).map { LeaveYear.containing(model.today, settings: settings, offset: $0).start } + [reservedYearStart])).sorted()
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Who is off?", selection: $who) {
                        Text("Zac").tag("zac")
                        Text("Adiba").tag("adiba")
                        if datesDecided { Text("Both").tag("both") }
                    }.pickerStyle(.segmented)
                } header: { Text("Who is off?") }
                Section {
                    TextField("e.g. Long weekend", text: $draft.value.title)
                        .accessibilityIdentifier("leave-title")
                } header: { Text("Name · optional") }
                Section {
                    Toggle("Dates decided", isOn: $datesDecided)
                    if datesDecided {
                        DatePicker("From", selection: $start, displayedComponents: .date)
                        if !draft.value.halfDay { DatePicker("To", selection: $end, in: start..., displayedComponents: .date) }
                        Toggle("Half day", isOn: $draft.value.halfDay)
                    } else {
                        TextField("Days to reserve", value: $reservedDays, format: .number)
                            .keyboardType(.decimalPad)
                        Picker("Leave year", selection: $reservedYearStart) {
                            ForEach(yearOptions, id: \.self) { year in
                                Text("From \(PlanningDay.short(year, year: true))").tag(year)
                            }
                        }
                    }
                } footer: {
                    if !datesDecided { Text("Reserve days now, add dates later. Add a separate reservation for each person.") }
                }
                Section {
                    ForEach(people) { person in
                        if let settings = model.settings(for: person) {
                            HStack {
                                Text(person.title)
                                Spacer()
                                Text("\(PlanningDay.number(LeaveCalculator.cost(preview, settings: settings, holidays: model.holidays))) days")
                                    .fontWeight(.semibold).foregroundStyle(CupboardTheme.forest)
                            }
                            if datesDecided {
                                if let warning = LeaveCalculator.warning(from: PlanningDay.key(start), through: PlanningDay.key(end), settings: settings, holidays: model.holidays) {
                                    Text(warning).font(.caption).foregroundStyle(CupboardTheme.warning)
                                }
                            }
                        } else {
                            Text("Set \(person.title)'s allowance in Leave settings to calculate days.")
                                .font(.footnote).foregroundStyle(CupboardTheme.secondaryText)
                        }
                    }
                } header: { Text(datesDecided ? "From annual allowance" : "Reserved") }
                footer: { if datesDecided { Text("Working days only. Bank holidays are counted separately.") } }
                PlanningFormError(message: error)
                if draft.isExisting { Section { Button("Delete time off", role: .destructive) { confirmsDelete = true } } }
            }
            .scrollContentBackground(.hidden)
            .background(CupboardTheme.background)
            .navigationTitle(draft.isExisting ? "Time off" : "New time off")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { perform {
                        draft.value = preview
                        try await model.saveBooking(draft)
                    } }.fontWeight(.semibold).disabled(isSaving)
                }
            }
            .onChange(of: start) { _, date in if end < date { end = date } }
            .onChange(of: datesDecided) { _, decided in
                if !decided && who == "both" { who = "zac" }
                updateReservationYear()
            }
            .onChange(of: who) { _, _ in updateReservationYear() }
            .confirmationDialog("Delete this time off?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete time off", role: .destructive) { perform {
                    try await model.delete(id: draft.id, kind: .leaveBooking, base: draft.baseRevision)
                } }
            }
        }
        .tint(CupboardTheme.forest)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .environment(\.timeZone, PlanningDay.calendar.timeZone)
        .interactiveDismissDisabled(isSaving)
    }
    private func updateReservationYear() {
        let person = people.first ?? .zac
        let settings = model.settings(for: person) ?? .empty(for: person)
        reservedYearStart = LeaveYear.containing(model.today, settings: settings).start
    }
    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        isSaving = true
        Task {
            do { try await action(); dismiss() }
            catch { self.error = error.localizedDescription }
            isSaving = false
        }
    }
}

struct LeaveSettingsEditorView: View {
    @ObservedObject var model: PlanningViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LeaveSettingsEditorContext
    @State private var usesOverride: Bool
    @State private var overrideDays: Double
    @State private var overrideEstimated: Bool
    @State private var overrideNote: String
    @State private var usesOpening: Bool
    @State private var openingDate: Date
    @State private var openingDays: Double
    @State private var openingEstimated: Bool
    @State private var bookedDaysIncluded: Double
    @State private var removesOldOverrides = false
    @State private var error: String?
    @State private var isSaving = false
    private let originalYearStart: String
    private let originalOpeningDate: String?

    init(model: PlanningViewModel, context: LeaveSettingsEditorContext) {
        self.model = model
        _draft = State(initialValue: context)
        let year = LeaveYear.containing(context.referenceDay ?? model.today, settings: context.value)
        originalYearStart = year.start
        let override = context.value.allowanceOverrides.last { $0.yearStart == year.start }
        _usesOverride = State(initialValue: override != nil)
        _overrideDays = State(initialValue: override?.days ?? context.value.annualDays)
        _overrideEstimated = State(initialValue: override?.estimated ?? false)
        _overrideNote = State(initialValue: override?.note ?? "")
        let opening = context.value.openingBalances.filter { $0.asOf >= year.start && $0.asOf <= year.end }.max { $0.asOf < $1.asOf }
        originalOpeningDate = opening?.asOf
        _usesOpening = State(initialValue: opening != nil)
        _openingDate = State(initialValue: PlanningDay.date(opening?.asOf ?? model.today) ?? Date())
        _openingDays = State(initialValue: opening?.days ?? 0)
        _openingEstimated = State(initialValue: opening?.estimated ?? false)
        _bookedDaysIncluded = State(initialValue: opening?.bookedDaysIncluded ?? 0)
    }

    private var currentYear: LeaveYear { LeaveYear.containing(draft.referenceDay ?? model.today, settings: draft.value) }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Employer · optional", text: $draft.value.employer)
                    HStack {
                        Text("Annual days")
                        Spacer()
                        TextField("Days", value: $draft.value.annualDays, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("leave-annual-days")
                    }
                } header: { Text(draft.value.person.title) }
                Section {
                    Picker("Month", selection: $draft.value.yearStartMonth) {
                        ForEach(1...12, id: \.self) { month in
                            Text(PlanningDay.calendar.monthSymbols[month - 1]).tag(month)
                        }
                    }
                    Stepper("Day \(draft.value.yearStartDay)", value: $draft.value.yearStartDay, in: 1...31)
                } header: { Text("Year starts") }
                footer: { Text("No automatic carry-over. Set any agreed adjustment in the year's allowance.") }
                Section {
                    HStack(spacing: 2) {
                        ForEach(1...7, id: \.self) { day in
                            let selected = draft.value.workdays.contains(day)
                            Button {
                                if selected { draft.value.workdays.removeAll { $0 == day } }
                                else { draft.value.workdays.append(day); draft.value.workdays.sort() }
                            } label: {
                                Text(["M", "T", "W", "T", "F", "S", "S"][day - 1])
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 42)
                                    .background(selected ? CupboardTheme.forestFill : CupboardTheme.background, in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundStyle(selected ? Color.white : CupboardTheme.secondaryText)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"][day - 1])
                            .accessibilityAddTraits(selected ? [.isSelected] : [])
                        }
                    }
                } header: { Text("Working days") }
                Section {
                    Picker("Region", selection: $draft.value.bankHolidayRegion) {
                        ForEach(BankHolidayRegion.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Bank holidays on top", isOn: $draft.value.bankHolidaysExtra)
                } header: { Text("Bank holidays") }
                footer: { Text("When off, working-day bank holidays come out of the allowance. They are never counted twice.") }
                Section {
                    Toggle("Different yearly allowance", isOn: $usesOverride)
                    if usesOverride {
                        HStack {
                            Text("This year's days")
                            Spacer()
                            TextField("Days", value: $overrideDays, format: .number)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                        Toggle("Estimated", isOn: $overrideEstimated)
                        TextField("Note · optional", text: $overrideNote, axis: .vertical)
                    }
                } header: { Text("From \(PlanningDay.short(currentYear.start, year: true))") }
                footer: { Text("For a part-year allowance. Future years use the annual days above.") }
                Section {
                    Toggle("Start from a known balance", isOn: $usesOpening)
                    if usesOpening {
                        DatePicker("As of", selection: $openingDate, displayedComponents: .date)
                        HStack {
                            Text("Days remaining")
                            Spacer()
                            TextField("Days", value: $openingDays, format: .number)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                        Toggle("Estimated", isOn: $openingEstimated)
                        HStack {
                            Text("Already-booked days included")
                            Spacer()
                            TextField("Days", value: $bookedDaysIncluded, format: .number)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                    }
                } header: { Text("Opening balance") }
                footer: { Text("If the balance already deducts trips listed here, enter those days as already booked. Earlier leave stays unknown.") }
                if draft.value.allowanceOverrides.contains(where: { $0.yearStart != originalYearStart && $0.yearStart.suffix(6) != currentYear.start.suffix(6) }) {
                    Section {
                        Toggle("Remove older yearly allowances", isOn: $removesOldOverrides)
                    } footer: { Text("Changing the reset date needs old year-specific allowances removed. This year's value is kept above.") }
                }
                PlanningFormError(message: error)
            }
            .scrollContentBackground(.hidden)
            .background(CupboardTheme.background)
            .navigationTitle("\(draft.value.person.title)'s settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.fontWeight(.semibold).disabled(isSaving)
                }
            }
        }
        .tint(CupboardTheme.forest)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .environment(\.timeZone, PlanningDay.calendar.timeZone)
        .interactiveDismissDisabled(isSaving)
    }

    private func save() {
        var updated = draft
        updated.value.employer = updated.value.employer.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.value.allowanceOverrides.removeAll { $0.yearStart == originalYearStart || $0.yearStart == currentYear.start }
        let incompatible = updated.value.allowanceOverrides.contains { $0.yearStart.suffix(6) != currentYear.start.suffix(6) }
        if incompatible && !removesOldOverrides {
            error = "Remove the older yearly allowances before changing the reset date."
            return
        }
        if removesOldOverrides { updated.value.allowanceOverrides.removeAll { $0.yearStart.suffix(6) != currentYear.start.suffix(6) } }
        if usesOverride {
            updated.value.allowanceOverrides.append(LeaveAllowanceOverride(yearStart: currentYear.start, days: overrideDays, estimated: overrideEstimated,
                                                                           note: overrideNote.isEmpty ? nil : overrideNote))
        }
        if let originalOpeningDate { updated.value.openingBalances.removeAll { $0.asOf == originalOpeningDate } }
        if usesOpening {
            let asOf = PlanningDay.key(openingDate)
            guard asOf >= currentYear.start, asOf <= currentYear.end, asOf <= model.today else {
                error = "The opening balance must be in this leave year, on or before today."
                return
            }
            updated.value.openingBalances.removeAll { $0.asOf == asOf }
            updated.value.openingBalances.append(LeaveOpeningBalance(asOf: asOf, days: openingDays, estimated: openingEstimated,
                                                                    bookedDaysIncluded: bookedDaysIncluded > 0 ? bookedDaysIncluded : nil))
        }
        isSaving = true
        Task {
            do { try await model.saveSettings(updated); dismiss() }
            catch { self.error = error.localizedDescription }
            isSaving = false
        }
    }
}
