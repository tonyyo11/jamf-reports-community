import Foundation

/// The sortable columns of Health Audit's three tables and the value each sorts by. Column ids
/// are fixed English ids: they are also stored (`TableSort.stored`), so a title never stands in.
extension AuditView {
    enum FindingColumn: String, CaseIterable { case finding, severity, category, affected }
    enum HygieneColumn: String, CaseIterable { case name, type, id, members }
    enum DuplicateColumn: String, CaseIterable { case serial, names, lastContact }

    /// Each table's default: the order it has always opened in. Duplicate serials has none.
    static let findingDefaultSort = TableSort<AuditFinding>(column: FindingColumn.finding.rawValue)
    static let hygieneDefaultSort = TableSort<UnusedGroup>(column: HygieneColumn.name.rawValue)

    static let findingColumns = FindingColumn.allCases.map(\.rawValue)
    static let hygieneColumns = HygieneColumn.allCases.map(\.rawValue)
    static let duplicateColumns = DuplicateColumn.allCases.map(\.rawValue)

    /// The Finding column sorts by the label it shows, which `pro audit`'s raw name can differ
    /// from. Severity sorts by rank, not by its raw text, and a count nobody reported is absent.
    nonisolated static func findingSortValue(
        _ finding: AuditFinding, _ column: String
    ) -> SortValue? {
        switch FindingColumn(rawValue: column) {
        case .finding: SortValue.nonEmpty(finding.label)
        case .severity: AuditSeverity(known: finding.severity).map { .number(Double($0.rawValue)) }
        case .category: SortValue.nonEmpty(LShown(finding.category).capitalized)
        case .affected: finding.reportedAffected.map { .number(Double($0)) }
        case nil: nil
        }
    }

    /// The Type column sorts by the label it shows. A group ID that is not a whole number is
    /// absent: Jamf's are, and a made-up 0 would sort it first.
    nonisolated static func hygieneSortValue(
        _ group: UnusedGroup, _ column: String
    ) -> SortValue? {
        switch HygieneColumn(rawValue: column) {
        case .name: SortValue.nonEmpty(group.name)
        case .type: SortValue.nonEmpty(groupTypeLabel(group.type))
        case .id: Int(group.id).map { .number(Double($0)) }
        case .members: group.memberCount.map { .number(Double($0)) }
        case nil: nil
        }
    }

    /// A group of duplicates sorts by its newest record's last contact: the table lists every
    /// record's, and the newest says whether the serial is still in use.
    nonisolated static func duplicateSortValue(
        _ group: DuplicateSerialService.SerialGroup, _ column: String
    ) -> SortValue? {
        switch DuplicateColumn(rawValue: column) {
        case .serial: SortValue.nonEmpty(group.serial)
        case .names: SortValue.nonEmpty(group.records.map(\.name).joined(separator: ", "))
        case .lastContact: newestLastContact(group).map { .date($0) }
        case nil: nil
        }
    }

    /// The newest record's last contact that parses; the cell shows it, so what a click sorts
    /// by is what the row reads.
    nonisolated static func newestLastContact(
        _ group: DuplicateSerialService.SerialGroup
    ) -> Date? {
        group.records.compactMap { ISO8601Time.parse($0.lastContact) }.max()
    }

    nonisolated static func groupTypeLabel(_ type: String) -> String {
        type.lowercased() == "static" ? L("Static") : L("Smart")
    }
}
