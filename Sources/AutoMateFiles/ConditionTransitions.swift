import Foundation

/// Moment, w którym wynik warunku zmienia się **sam z upływem czasu** (plik się nie zmienia): „dodany w ciągu ostatnich 7 dni”
/// przestaje być prawdą dokładnie w chwili `data dodania + 7 dni`. Silnik trzyma jeden timer na najbliższy taki moment w całym
/// zbiorze plików, więc reguły oparte na wieku działają bez odpytywania folderów.
///
/// Zmiana wyniku wynikająca z samego pliku (nowa data, tag) idzie przez FSEvents, nie przez ten timer.
extension ConditionEvaluator {
    /// Najwcześniejsza chwila ściśle po `context.now`, w której wynik któregokolwiek warunku w drzewie może się zmienić
    /// (pierwsza pełna sekunda, w której ewaluator daje już inny wynik niż sekundę wcześniej);
    /// `nil`, gdy żaden warunek nie zależy od upływu czasu. Negacja nie zmienia momentu zmiany, więc go nie dotyczy.
    public func nextTransition(of node: ConditionNode, for snapshot: FileSnapshot, context: EvaluationContext) -> Date? {
        node.leaves.compactMap { transition(of: $0, snapshot, context) }.min()
    }

    func transition(of condition: Condition, _ snapshot: FileSnapshot, _ context: EvaluationContext) -> Date? {
        let value: Date?
        switch condition.attribute {
        case .dateAdded: value = snapshot.dateAdded
        case .dateCreated: value = snapshot.dateCreated
        case .dateModified: value = snapshot.dateModified
        case .dateLastOpened: value = snapshot.dateLastOpened
        case .dateTaken: value = snapshot.dateTaken
        case .dateLastMatched: value = context.dateLastMatched
        case .currentTime:
            guard case .number(let target) = condition.value else { return nil }
            // Wynik zmienia się o północy i w minucie granicznej (po godzinie: minutę po niej; przed godziną: równo o niej).
            let boundary = Int(target) + (condition.op == .isAfter ? 1 : 0)
            func next(_ minutes: Int) -> Date? {
                calendar.nextDate(after: context.now, matching: DateComponents(hour: (minutes / 60) % 24, minute: minutes % 60, second: 0), matchingPolicy: .nextTime)
            }
            return [next(boundary), next(0)].compactMap { $0 }.min()
        default: return nil
        }
        guard let value else { return nil }
        switch (condition.op, condition.value) {
        case (.inLast, .duration(let duration)):
            return duration.problem == nil ? inLastTransition(value, duration, now: context.now) : nil
        case (.isToday, .none):
            return todayTransition(value, now: context.now)
        default:
            return nil                         // porównania ze stałą datą i „po ostatnim dopasowaniu” nie zależą od zegara
        }
    }

    // MARK: - „W ciągu ostatnich”

    /// Zgodnie z ewaluatorem warunek jest prawdziwy, dopóki `value >= teraz − okres` (kalendarzowo). Zmiana następuje w pierwszej
    /// sekundzie, w której dolna granica przekracza `value`. Dolna granica rośnie monotonicznie, więc szukamy jej bisekcją;
    /// samo `value + okres` bywa błędne przy końcu miesiąca (31 stycznia + 1 miesiąc) i na granicy zmiany czasu.
    private func inLastTransition(_ value: Date, _ duration: RelativeDuration, now: Date) -> Date? {
        func flipped(at moment: Date) -> Bool {
            guard let lower = lowerBound(duration, from: moment) else { return true }
            return lower > value
        }
        if flipped(at: now) { return nil }                         // już fałszywe i takie zostanie
        guard var high = upperGuess(value, duration, flipped: flipped) else { return nil }
        var low = now                                              // tu jeszcze prawdziwe
        // Bisekcja na pełnych sekundach (ostatnia sekunda „prawdy” = low, pierwsza „fałszu” = high).
        while high.timeIntervalSince(low) > 1 {
            let middle = Date(timeIntervalSince1970: ((low.timeIntervalSince1970 + high.timeIntervalSince1970) / 2).rounded(.down))
            if middle <= low { break }
            if flipped(at: middle) { high = middle } else { low = middle }
        }
        return high
    }

    /// Chwila, w której na pewno jest już „fałsz”: `value + okres` z zapasem na przesunięcia kalendarza.
    private func upperGuess(_ value: Date, _ duration: RelativeDuration, flipped: (Date) -> Bool) -> Date? {
        guard var guess = calendar.date(byAdding: duration.unit.calendarComponent, value: duration.amount, to: value) else { return nil }
        guess = guess.addingTimeInterval(3 * 86_400)
        for _ in 0..<12 {
            if flipped(guess) { return guess }
            guess = guess.addingTimeInterval(7 * 86_400)
        }
        return nil
    }

    // MARK: - „Dzisiaj”

    /// Wynik zmienia się o północy: z fałszu na prawdę o początku dnia daty z przyszłości, z prawdy na fałsz o początku następnego dnia.
    private func todayTransition(_ value: Date, now: Date) -> Date? {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: value)
        if day > today { return day }
        if day == today { return calendar.date(byAdding: .day, value: 1, to: day) }
        return nil                                                // przeszłość: fałsz na zawsze
    }
}
