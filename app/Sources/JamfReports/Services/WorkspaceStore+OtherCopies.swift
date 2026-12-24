import Foundation

/// Other copies of the app on this Mac, as the Automation screens and the health strip see them.
extension WorkspaceStore {
    /// Nothing in demo mode, and no look: a banner found before it would still move a real app.
    func refreshOtherCopies(
        find: @MainActor () async -> RenameUpgrade.Found = {
            await RenameUpgrade.findOtherCopies()
        }
    ) async {
        // Counted before the demo check: a search still looking says nothing after this call.
        otherCopySearches += 1
        let search = otherCopySearches
        guard !demoMode else {
            otherCopies = ([], "")
            return
        }
        let moves = otherCopyMoves
        let found = await find()
        // A newer search has started, or a copy went to the Trash while this one ran and may
        // still be listed.
        guard search == otherCopySearches, moves == otherCopyMoves else { return }
        // Demo mode may have been turned on while the search ran.
        otherCopies = demoMode ? ([], "") : found
    }

    var otherCopyState: RenameUpgrade.OtherCopyState? {
        guard !demoMode, !otherCopies.copies.isEmpty else { return nil }
        let running = RenameUpgrade.bundle(holding: Bundle.main.executableURL)
        let runs = otherCopies.copies.contains {
            RenameUpgrade.mayStartScheduledRuns($0, running: running, status: tickerStatus)
        }
        return runs ? .startsRuns : .present
    }

    /// `copy` is in the Trash. Not `registered`: the background item is still to be moved, and
    /// the banner stays to say so on whichever Automation screen is opened.
    func otherCopyTrashed(_ copy: URL, registered: Bool) {
        otherCopyMoves += 1
        otherCopies.copies.removeAll { $0 == copy }
        // One background item serves every copy, so a later copy's registration finishes this
        // one too, as `alignTicker` does when it makes the item anew.
        copyAwaitingTickerMove = registered ? nil : copy
        // The health strip says the item's state now, not at the next recheck.
        Task { await refreshAutomationHealth() }
    }
}
