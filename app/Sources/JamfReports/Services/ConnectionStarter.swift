import Foundation

/// What the Data Sources Connection card shows for the active profile.
enum ConnectionCardState: Equatable {
    case member(Connection)
    /// A Platform API profile in no connection; the card offers to start one.
    case canStart
    /// A Platform API profile, and this Mac's connections file could not be read, so whether it is
    /// in one is not known. Starting one is still offered: the save keeps a copy of the old file.
    case unreadable
    case hidden

    static func resolve(
        profile: String, authMethod: String, connections: [Connection], unreadable: Bool
    ) -> ConnectionCardState {
        if let connection = connections.first(where: {
            $0.members.contains { $0.profile == profile }
        }) {
            return .member(connection)
        }
        guard ReauthenticateSheet.prefersPlatformGateway(authMethod: authMethod) else {
            return .hidden
        }
        return unreadable ? .unreadable : .canStart
    }
}

/// Starts a Connection from a Platform API profile that is in none.
enum ConnectionStarter {
    struct Refusal: LocalizedError {
        let errorDescription: String?
    }

    /// Records `profile` as the first member of a connection named after it. The region comes
    /// from the profile's server (`storedURL`, as the profile list shows it) and the ID and
    /// level from jamf-cli's config text when it holds them; otherwise the ID stays blank, the
    /// level is environment, and Update credentials for all skips the member.
    @discardableResult
    static func start(
        profile: String, storedURL: String, configText: String?, store: ConnectionStore
    ) throws -> Connection {
        let stored = GatewayRegion.startingURL(fromStored: storedURL)
        if let stored, case .retired = GatewayRegion.check(stored) {
            throw Refusal(errorDescription: GatewayRegion.retiredRefusal)
        }
        let region = stored.map { Connection.Region.region(forGatewayURL: $0) } ?? .other
        let scope = configText.flatMap {
            DiagnosticBundleService.platformScope(profile: profile, inConfig: $0)
        }
        return try store.recordMember(
            profile: profile, scopeID: scope?.id ?? "", product: .unknown,
            region: region, level: scope?.level ?? .environment, replacingInvalid: true)
    }
}
