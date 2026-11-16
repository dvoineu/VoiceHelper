import Foundation

/// Validates one explicitly initiated browser-to-app handoff. It does not
/// initiate a browser session or merge PostHog identities on its own.
@MainActor
final class AnalyticsHandoff {
    private var pending: (state: UUID, expires: Date)?
    private let scheme: String
    private let now: () -> Date
    private let newState: () -> UUID

    init(scheme: String = AppIdentity.urlScheme(),
         now: @escaping () -> Date = Date.init,
         newState: @escaping () -> UUID = UUID.init) {
        self.scheme = scheme
        self.now = now
        self.newState = newState
    }

    func begin(analyticsAvailable: Bool) -> UUID? {
        guard analyticsAvailable else { return nil }
        let state = newState()
        pending = (state, now().addingTimeInterval(600))
        return state
    }

    func consume(_ url: URL, analyticsAvailable: Bool) -> UUID? {
        guard analyticsAvailable else { pending = nil; return nil }
        guard let pending, now() < pending.expires,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == scheme, components.host == "analytics-link",
              components.path.isEmpty, components.fragment == nil,
              components.user == nil, components.password == nil, components.port == nil,
              let items = components.queryItems, items.count == 2,
              Set(items.map(\.name)) == Set(["state", "visitor"]),
              let stateText = items.first(where: { $0.name == "state" })?.value,
              let state = UUID(uuidString: stateText), state == pending.state,
              let visitorText = items.first(where: { $0.name == "visitor" })?.value,
              let visitor = UUID(uuidString: visitorText) else { return nil }
        self.pending = nil
        return visitor
    }

    func cancel() { pending = nil }
}
