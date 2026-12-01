import Foundation

/// Events that already happened, kept for the calendar after the readings move on (a refill vanishes from a reading as
/// soon as the next one is reported). Each check remembers the upcoming events as they stand; one whose date has passed
/// by the next check is logged. An event that changed or went away before its date, such as a renewal date edited or a
/// plan cancelled, is never logged.
public struct EventHistory: Codable, Equatable {
    /// Upcoming events as of the last check.
    public var upcoming: [TimelineEvent] = []
    /// Events that happened, oldest first.
    public var past: [TimelineEvent] = []
    /// How long a logged event is kept.
    public static let keepDays = 400.0

    public init() {}

    /// Logs what has happened since the last check and remembers what is coming. `accounts` are the ids that still
    /// exist: a deleted account's history goes with it. Returns whether anything changed.
    @discardableResult
    public mutating func record(_ events: [TimelineEvent], accounts: Set<String>, now: Date) -> Bool {
        let before = self
        var known = Set(past.map(\.id))
        // What was coming at the last check and is now over, plus anything the current readings date in the past.
        for event in (upcoming + events).filter({ $0.date <= now }).sorted(by: { $0.date < $1.date })
        where !known.contains(event.id) && accounts.contains(event.accountID) {
            var logged = event
            // How much was at stake came from a reading taken before the event; after it, that figure no longer holds.
            logged.atRisk = nil
            past.append(logged)
            known.insert(event.id)
        }
        let cutoff = now.addingTimeInterval(-Self.keepDays * 86400)
        past = past.filter { $0.date > cutoff && accounts.contains($0.accountID) }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        upcoming = events.filter { $0.date > now }
        return self != before
    }
}
