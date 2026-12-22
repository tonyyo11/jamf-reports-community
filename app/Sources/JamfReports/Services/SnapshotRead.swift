import Foundation

/// What a surface may say about one kind's newest snapshot: nothing is there, something is there
/// and nothing usable was read, or rows were read (`[]` is a measured zero, not a failure). A
/// reader returns this instead of rows plus flags, so a file that could not be read cannot be
/// shown as an empty list (review checklist class 2). `measured` is optional on purpose: nil is
/// "not measured", never zero rows.
enum SnapshotRead<Value: Sendable>: Sendable {
    /// No file for the kind: never collected, or the file went away before it was read.
    case notCollected
    /// A file, a link or a folder is there and nothing was read from it.
    case notRead(PostureReadFailure)
    case value(Value)

    var measured: Value? {
        if case .value(let value) = self { value } else { nil }
    }

    var failure: PostureReadFailure? {
        if case .notRead(let failure) = self { failure } else { nil }
    }
}

extension SnapshotRead: Equatable where Value: Equatable {}
