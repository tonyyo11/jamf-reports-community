import Foundation

/// Why a device needs attention. Each reason is a check the app already has; none is new.
/// `allInOrder` is the severity order, most severe first, and the order of the list's groups.
enum AttentionReason: Codable, Hashable, Sendable {
    case jailbroken, noJamfBinary, agentDisconnected, highRisk
    case management(ManagementHealth.Finding)
    case unmanaged, passcode, dataProtection, neverInventoried, contactGap, stale
    case signaturesBehind, agentBehindInstaller, osBehind, updateErrors

    /// Management reasons are the gap and warning findings, as `ManagementHealth.needsAttention`
    /// counts them; a neutral finding is a count, never a reason.
    static var allInOrder: [AttentionReason] {
        [.jailbroken, .noJamfBinary, .agentDisconnected, .highRisk]
            + ManagementHealth.Finding.allCases.filter { $0.kind != .neutral }.map(management)
            + [.unmanaged, .passcode, .dataProtection, .neverInventoried, .contactGap, .stale,
               .signaturesBehind, .agentBehindInstaller, .osBehind, .updateErrors]
    }

    /// The reasons that apply to `device`, most severe first: `checks` holds what each source's
    /// own functions found (stale, contact gap, mobile findings and so on, worked out by
    /// `FleetDeviceStore`); the device adds its risk level, management findings and Protect
    /// facts.
    static func reasons(
        for device: FleetDevice, checks: Set<AttentionReason>,
        order: [AttentionReason] = allInOrder
    ) -> [AttentionReason] {
        var found = checks
        if let level = device.riskLevel, level >= .high { found.insert(.highRisk) }
        for finding in device.managementFindings where finding.kind != .neutral {
            found.insert(.management(finding))
        }
        if let protect = device.protect {
            if protect.disconnected { found.insert(.agentDisconnected) }
            if protect.signaturesBehind { found.insert(.signaturesBehind) }
            if protect.agentBehindInstaller { found.insert(.agentBehindInstaller) }
        }
        return order.filter(found.contains)
    }

    /// The reason a mobile finding is; `stale` is judged by the store with the rules.
    init?(mobile finding: MobileFinding) {
        switch finding {
        case .jailbreak: self = .jailbroken
        case .unmanaged: self = .unmanaged
        case .passcode: self = .passcode
        case .dataProtection: self = .dataProtection
        case .osBehind: self = .osBehind
        case .updateErrors: self = .updateErrors
        default: return nil
        }
    }

    /// The issues-block figure whose level can move this reason up; most reasons have none.
    func issueFigure(for source: DeviceSource) -> IssueFigure? {
        switch self {
        case .stale:
            switch source {
            case .jamfProComputer: .staleMacs
            case .jamfProMobile: .staleDevices
            case .jamfSchool: nil
            }
        case .jailbroken: .jailbroken
        case .agentDisconnected: .protectDisconnected
        case .signaturesBehind: .protectSignaturesBehind
        default: nil
        }
    }

    /// `allInOrder` with the reasons whose figure is over its level first; each part keeps the
    /// severity order. A stale reason moves up when either stale figure is over.
    static func order(overLevel: Set<IssueFigure>) -> [AttentionReason] {
        let raised = allInOrder.filter { reason in
            DeviceSource.allCases.contains {
                reason.issueFigure(for: $0).map(overLevel.contains) ?? false
            }
        }
        return raised + allInOrder.filter { !raised.contains($0) }
    }
}
