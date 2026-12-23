import Foundation

/// The alert the Schedules screen raises after a write: a failure, or the notice that an unusable
/// list was kept aside. A save from the New schedule sheet finishes while the sheet is closing,
/// and SwiftUI can drop an alert requested then, so that alert waits for the sheet's `onDismiss`
/// (`sheetClosed()`) and is shown from there.
struct ScheduleWriteAlert: Equatable {
    struct Content: Equatable {
        let title: String
        let message: String
    }

    private(set) var shown: Content?
    private(set) var pending: Content?
    private(set) var sheetIsClosing = false

    static func failure(_ message: String) -> Content {
        Content(title: L("Write Error"), message: message)
    }

    static func setAside(_ aside: URL) -> Content {
        Content(
            title: L("Schedule list replaced"), message: ScheduleStore.setAsideNotice(aside))
    }

    /// The sheet's save was submitted: the alert it may raise waits until the sheet is gone.
    mutating func sheetBeginsClosing() { sheetIsClosing = true }

    /// The sheet is gone: an alert held for it is shown now.
    mutating func sheetClosed() {
        sheetIsClosing = false
        if let held = pending {
            shown = held
            pending = nil
        }
    }

    mutating func raise(_ content: Content) {
        if sheetIsClosing { pending = content } else { shown = content }
    }

    /// The user closed the alert.
    mutating func dismiss() { shown = nil }
}
