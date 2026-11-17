import Foundation

public enum LookupPolicy {
    public enum Decision { case search, reuse, wait }
    public static func decision(_ state: ProductState, now: Date = Date()) -> Decision {
        guard state.lookupVersion == AppVersion.value, let stamp = state.lastLookupAt,
              let date = ISO8601DateFormatter().date(from: stamp) else { return .search }
        let age = now.timeIntervalSince(date)
        guard age >= 0 else { return .search }
        if state.lookupStatus == "found", !state.candidates.isEmpty, age < 24 * 3600 { return .reuse }
        return age < 60 ? .wait : .search
    }
}
