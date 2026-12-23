import Foundation
import Testing
@testable import JamfReports

struct ScheduleExtensionsTests {

    @Test("Plain language summary for daily schedules")
    func plainLanguageSummaryDaily() {
        let schedule = Schedule(
            name: "Test",
            profile: "test",
            schedule: "Daily 08:00",
            cadence: "daily",
            mode: .jamfCLIFull,
            next: "—",
            last: "—",
            lastStatus: .ok,
            artifacts: [],
            enabled: true
        )

        #expect(schedule.plainLanguageSummary(locale: Locale(identifier: "en_GB")) == "Daily at 8:00 — collects snapshots and builds a workbook")
    }

    @Test("Plain language summary for weekday schedules")
    func plainLanguageSummaryWeekdays() {
        let schedule = Schedule(
            name: "Test",
            profile: "test",
            schedule: "Weekdays 06:00",
            cadence: "weekdays",
            mode: .snapshotOnly,
            next: "—",
            last: "—",
            lastStatus: .ok,
            artifacts: [],
            enabled: true
        )

        #expect(schedule.plainLanguageSummary(locale: Locale(identifier: "en_GB")) == "Every weekday at 6:00 — collects snapshots only")
    }

    @Test("Plain language summary for weekly schedules")
    func plainLanguageSummaryWeekly() {
        let schedule = Schedule(
            name: "Test",
            profile: "test",
            schedule: "Mon 07:30",
            cadence: "weekly",
            mode: .jamfCLIFull,
            next: "—",
            last: "—",
            lastStatus: .ok,
            artifacts: [],
            enabled: true
        )

        #expect(schedule.plainLanguageSummary(locale: Locale(identifier: "en_GB")) == "Every Monday at 7:30 — collects snapshots and builds a workbook")
    }

    @Test("Plain language summary for jamf-cli-only mode")
    func plainLanguageSummaryJamfCLIOnly() {
        let schedule = Schedule(
            name: "Test",
            profile: "test",
            schedule: "Daily 09:15",
            cadence: "daily",
            mode: .jamfCLIOnly,
            next: "—",
            last: "—",
            lastStatus: .ok,
            artifacts: [],
            enabled: true
        )

        #expect(schedule.plainLanguageSummary(locale: Locale(identifier: "en_GB")) == "Daily at 9:15 — builds a workbook from cached data")
    }

    @Test("Plain language summary without time component")
    func plainLanguageSummaryNoTime() {
        let schedule = Schedule(
            name: "Test",
            profile: "test",
            schedule: "manual",
            cadence: "custom",
            mode: .snapshotOnly,
            next: "—",
            last: "—",
            lastStatus: .ok,
            artifacts: [],
            enabled: true
        )

        #expect(schedule.plainLanguageSummary(locale: Locale(identifier: "en_GB")) == "Manual — collects snapshots only")
    }

    @Test("Plain language summary for multiple weekly runs")
    func plainLanguageSummaryMultipleWeekly() {
        let schedule = Schedule(
            name: "Test",
            profile: "test",
            schedule: "5× weekly · Mon 08:00",
            cadence: "custom",
            mode: .jamfCLIFull,
            next: "—",
            last: "—",
            lastStatus: .ok,
            artifacts: [],
            enabled: true
        )

        #expect(schedule.plainLanguageSummary(locale: Locale(identifier: "en_GB")) == "Multiple times per week at 8:00 — collects snapshots and builds a workbook")
    }

    @Test("A monthly cadence says the day once, and no suffix")
    func plainLanguageSummaryMonthly() {
        let schedule = Schedule(
            name: "Test", profile: "test", schedule: "1st 06:00", cadence: "monthly",
            mode: .backup, next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true)

        #expect(schedule.plainLanguageSummary(locale: Locale(identifier: "en_GB"))
            == "Day 1 of each month at 6:00 — backs up Jamf Pro configuration objects")
    }

    @Test("Migration nudge for jamfCLIOnly with launchAgentLabel")
    func migrationNudgeNeeded() {
        let schedule = Schedule(
            name: "Test",
            profile: "test",
            schedule: "Daily 08:00",
            cadence: "daily",
            mode: .jamfCLIOnly,
            next: "—",
            last: "—",
            lastStatus: .ok,
            artifacts: [],
            enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.test.daily"
        )

        #expect(schedule.needsMigrationNudge == true)
    }

    @Test("No migration nudge for jamfCLIOnly without launchAgentLabel")
    func migrationNudgeNotNeededWithoutLabel() {
        let schedule = Schedule(
            name: "Test",
            profile: "test",
            schedule: "Daily 08:00",
            cadence: "daily",
            mode: .jamfCLIOnly,
            next: "—",
            last: "—",
            lastStatus: .ok,
            artifacts: [],
            enabled: true,
            launchAgentLabel: nil
        )

        #expect(schedule.needsMigrationNudge == false)
    }

    @Test("No migration nudge for other modes")
    func migrationNudgeNotNeededOtherModes() {
        for mode in [Schedule.RunMode.snapshotOnly, .jamfCLIFull] {
            let schedule = Schedule(
                name: "Test",
                profile: "test",
                schedule: "Daily 08:00",
                cadence: "daily",
                mode: mode,
                next: "—",
                last: "—",
                lastStatus: .ok,
                artifacts: [],
                enabled: true,
                launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.test.daily"
            )

            #expect(schedule.needsMigrationNudge == false)
        }
    }
}