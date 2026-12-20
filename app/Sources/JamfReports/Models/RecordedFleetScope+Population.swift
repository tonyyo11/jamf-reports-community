import Foundation

extension RecordedFleetScope {
    /// Whether the day's Mac figures leave unmanaged Macs out: `macsKey` is the key the writer
    /// makes. A peer-written key is any text up to 64 characters, so a test that it exists reads
    /// a hand-edited `"macsKey": "x"` as a scoped day; only the writer's own key is one.
    var scopesMacs: Bool { macsKey == Self.unmanagedOut }

    /// As `scopesMacs`, for the mobile devices.
    var scopesMobile: Bool { mobileKey == Self.unmanagedOut }
}
