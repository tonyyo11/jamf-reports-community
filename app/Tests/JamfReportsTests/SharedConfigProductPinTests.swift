import XCTest
@testable import JamfReports

/// The workspace's product (Jamf Pro, Jamf School, Protect-only) is pinned per Mac on a shared
/// workspace: a peer's edit of the `profiles:` block or `school_cli` is drift, and
/// `EnvironmentProfiles.resolve` keeps answering the pinned product until this Mac confirms.
final class SharedConfigProductPinTests: XCTestCase {

    private typealias Key = SharedConfigPin.Key
    private let fileManager = FileManager.default
    private let profile = "prodpin"
    nonisolated(unsafe) private var root: URL!
    nonisolated(unsafe) private var workspace: URL!
    nonisolated(unsafe) private var appSupport: URL!
    nonisolated(unsafe) private var scratch: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-prodpin-\(UUID().uuidString.prefix(8))", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        scratch = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-prodpin-s-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        ProfileAuthMethod.invalidateCache()
    }

    override func tearDownWithError() throws {
        ProfileAuthMethod.invalidateCache()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: root)
        try? fileManager.removeItem(at: scratch)
    }

    // MARK: - Helpers

    private let shared = "shared_workspace:\n  enabled: true\n"

    private var configURL: URL { workspace.appendingPathComponent("config.yaml") }

    private func write(_ yaml: String) throws {
        try yaml.write(to: configURL, atomically: true, encoding: .utf8)
    }

    /// A config.yaml no reader can use: not UTF-8, so neither the decoder nor the pin reads it.
    private func writeUnreadable() throws {
        try Data([0xFF, 0xFE, 0xFD, 0x00]).write(to: configURL)
    }

    private func check(persist: Bool = true) -> SharedConfigPin.Check {
        SharedConfigPin.check(profile: profile, appSupport: appSupport, persist: persist)
    }

    private func resolve(
        _ name: String? = nil, pinned: Bool = true
    ) throws -> EnvironmentProfiles {
        let config = try ConfigLoader.load(from: configURL)
        return EnvironmentProfiles.resolve(
            config: config, workspace: name ?? profile, appSupport: appSupport, pinned: pinned)
    }

    private func confirmShown() throws {
        try SharedConfigPin.confirm(
            profile: profile, drifts: check().drifts, appSupport: appSupport)
    }

    private func storedPin() throws -> SharedConfigPin {
        try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
    }

    private func forgetPin() throws {
        if let url = SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport) {
            try? fileManager.removeItem(at: url)
        }
    }

    /// Both ways the file can say a workspace is Jamf Pro or Jamf School: the `profiles:` block,
    /// and the single-login keys an earlier build wrote.
    private var shapes: [(name: String, pro: String, school: String)] {
        [
            ("block", shared + "profiles:\n  jamf_pro: \(profile)\n",
             shared + "profiles:\n  jamf_school: \(profile)\n"),
            ("single login", shared,
             shared + "school_cli:\n  enabled: true\n  profile: \(profile)\n"),
        ]
    }

    // MARK: - Pro to School and back

    func testAPeersProductEditIsDriftAndThePinnedProductStaysInForceUntilConfirmed() throws {
        for shape in shapes {
            try forgetPin()
            try write(shape.pro)
            XCTAssertTrue(check().drifts.isEmpty, "\(shape.name): the first sight pins what it finds")
            XCTAssertEqual(try storedPin().product, "jamf_pro", shape.name)
            XCTAssertFalse(try resolve().isSchool, shape.name)

            try write(shape.school)
            let drifted = check()
            XCTAssertEqual(drifted.drifts.map(\.key), [.product], shape.name)
            XCTAssertEqual(drifted.drifts.first?.pinned, "Jamf Pro", shape.name)
            XCTAssertEqual(drifted.drifts.first?.current, "Jamf School", shape.name)
            let held = try resolve()
            XCTAssertFalse(held.isSchool, "\(shape.name): this Mac still runs Jamf Pro")
            XCTAssertEqual(held.jamfPro, profile, shape.name)
            XCTAssertNil(held.jamfSchool, shape.name)
            XCTAssertTrue(try resolve(pinned: false).isSchool, "\(shape.name): the file says School")

            try confirmShown()
            XCTAssertTrue(try resolve().isSchool, "\(shape.name): a confirmed edit is followed")
            XCTAssertEqual(try resolve().jamfSchool, profile, shape.name)
            XCTAssertTrue(check().drifts.isEmpty, shape.name)

            try write(shape.pro)
            XCTAssertEqual(check().drifts.map(\.key), [.product], "\(shape.name): and back")
            XCTAssertTrue(try resolve().isSchool, "\(shape.name): School until it is confirmed")
            try confirmShown()
            XCTAssertFalse(try resolve().isSchool, shape.name)
            XCTAssertEqual(try resolve().jamfPro, profile, shape.name)
        }
    }

    func testTheOverrideLeavesEverySlotButTheMDMAlone() throws {
        try write(shared + "profiles:\n  jamf_pro: \(profile)\n  platform: \(profile)\n"
                  + "  protect: p-login\n  security_cloud: jsc\n")
        _ = check()
        try write(shared + "profiles:\n  jamf_school: \(profile)\n  platform: \(profile)\n"
                  + "  protect: p-login\n  security_cloud: jsc\n")
        let held = try resolve()
        var expected = try resolve(pinned: false)
        expected.jamfPro = profile
        expected.jamfSchool = nil
        XCTAssertEqual(held, expected)
        XCTAssertEqual(held.namedOwner, profile)
    }

    // MARK: - The refusal stands

    func testAPinNeverOverridesTheBlocksRefusal() throws {
        try write(shared + "profiles:\n  jamf_pro: \(profile)\n")
        _ = check()
        let refusing = [
            ("both MDMs", "profiles:\n  jamf_pro: \(profile)\n  jamf_school: \(profile)\n"),
            ("another workspace's MDM", "profiles:\n  jamf_school: elsewhere\n"),
            ("no product", "profiles:\n  platform: \(profile)\n"),
        ]
        for (name, block) in refusing {
            try write(shared + block)
            let held = try resolve()
            let file = try resolve(pinned: false)
            XCTAssertNotNil(held.refusal(workspace: profile), name)
            XCTAssertEqual(held, file, "\(name): the file's slots stand, so its refusal does")
            XCTAssertEqual(
                held.refusal(workspace: profile), file.refusal(workspace: profile), name)
        }
    }

    // MARK: - Protect-only

    func testAPinnedProtectOnlyWorkspaceStaysProtectOnlyWhenAPeerAddsAnMDM() throws {
        try write(shared + "profiles:\n  protect: \(profile)\n")
        _ = check()
        XCTAssertEqual(try storedPin().product, "protect_only")
        try write(shared + "profiles:\n  jamf_pro: \(profile)\n  protect: \(profile)\n")
        XCTAssertTrue(check().drifts.contains { $0.key == .product })
        let held = try resolve()
        XCTAssertTrue(held.isProtectOnly)
        XCTAssertNil(held.jamfPro)
        XCTAssertNil(held.refusal(workspace: profile))
        try write(shared + "profiles:\n  jamf_school: \(profile)\n  protect: \(profile)\n")
        XCTAssertTrue(try resolve().isProtectOnly)
    }

    func testAPinnedJamfProWorkspaceStaysJamfProWhenAPeerMakesItProtectOnly() throws {
        try write(shared + "profiles:\n  jamf_pro: \(profile)\n  protect: \(profile)\n")
        _ = check()
        try write(shared + "profiles:\n  protect: \(profile)\n")
        XCTAssertTrue(check().drifts.contains { $0.key == .product })
        let held = try resolve()
        XCTAssertFalse(held.isProtectOnly)
        XCTAssertEqual(held.jamfPro, profile)
        XCTAssertFalse(held.isConfirmedProtectOnly(
            workspace: profile, appSupport: appSupport, persist: false))
    }

    func testAPinnedProtectOnlyWorkspaceStaysProtectOnlyWhenAPeerBringsBackTheOldKeys() throws {
        try write(shared + "profiles:\n  protect: \(profile)\n")
        _ = check()
        try write(shared + "protect:\n  enabled: true\n  profile: \(profile)\n")
        let held = try resolve()
        XCTAssertTrue(held.isProtectOnly)
        XCTAssertEqual(held.protect, profile)
        XCTAssertNil(held.jamfPro)
    }

    // MARK: - Upgrade, local workspaces, unreadable files

    func testAPinFromAnEarlierBuildAdoptsTheCurrentProductWithoutAskingOrListing() throws {
        try write(shapes[0].pro)
        _ = check()
        var older = try storedPin()
        older.pinnedKeys.removeAll { $0 == Key.product.rawValue }
        older.product = ""
        try SharedConfigPin.save(older, profile: profile, appSupport: appSupport)
        try write(shapes[0].school)
        XCTAssertTrue(try resolve().isSchool, "nothing is pinned for the product yet")
        let later = check()
        XCTAssertTrue(later.drifts.isEmpty, "adopted as found, no drift")
        XCTAssertTrue(later.review.isEmpty, "and no review entry")
        XCTAssertEqual(try storedPin().product, "jamf_school")
        XCTAssertTrue(try storedPin().pinnedKeys.contains(Key.product.rawValue))
        XCTAssertEqual(try storedPin().firstSightReview, older.firstSightReview)
        XCTAssertEqual(try storedPin().unconfirmed, older.unconfirmed)
        XCTAssertTrue(try resolve().isSchool)
    }

    func testAWorkspaceThatIsNotSharedHasNoPinAndFollowsItsFile() throws {
        try write("profiles:\n  jamf_pro: \(profile)\n")
        let local = check()
        XCTAssertTrue(local.isLocal)
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
        XCTAssertFalse(try resolve().isSchool)
        try write("profiles:\n  jamf_school: \(profile)\n")
        XCTAssertTrue(try resolve().isSchool, "no pin, no override")
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
    }

    func testAnUnreadableConfigUsesThePinnedProductAndNeverTheFilesValue() throws {
        try write(shared + "profiles:\n  jamf_school: \(profile)\n")
        _ = check()
        try writeUnreadable()
        let environment = EnvironmentProfiles.read(
            configURL: configURL, workspace: profile, appSupport: appSupport)
        XCTAssertNotNil(environment.unreadable)
        XCTAssertNotNil(environment.unreadableRefusal, "nothing routes on an unreadable file")
        XCTAssertTrue(environment.isSchool, "the pinned product, not the old-shape default")
        XCTAssertEqual(environment.jamfSchool, profile)
        let drifts = check().drifts
        XCTAssertTrue(drifts.contains { $0.key == .product && $0.current == SharedConfigPin.configUnreadableNote })
    }

    func testAnUnreadableConfigWithNoPinIsARefusalNotAProduct() throws {
        try writeUnreadable()
        let environment = EnvironmentProfiles.read(
            configURL: configURL, workspace: profile, appSupport: appSupport)
        XCTAssertNotNil(environment.unreadableRefusal)
        XCTAssertNil(SharedConfigPin.pinnedProduct(profile: profile, appSupport: appSupport))
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
    }

    /// `check` shows every key changed for a pin it cannot read; the pin holds no product, so
    /// `resolve` reads the file.
    func testAPinThatCannotBeReadHoldsNoProduct() throws {
        try write(shapes[0].pro)
        _ = check()
        let url = try XCTUnwrap(SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try Data("not json".utf8).write(to: url)
        try write(shapes[0].school)
        XCTAssertNil(SharedConfigPin.pinnedProduct(profile: profile, appSupport: appSupport))
        XCTAssertTrue(try resolve().isSchool)
        XCTAssertTrue(check().drifts.contains { $0.key == .product })
    }

    /// A first sight or an adoption while the file names no product pins "none". A peer who then
    /// names one is drift, and `resolve` has no pinned product to hold, so it follows the file.
    /// A pin taken while the file names no product holds none. A product named later is a first
    /// sight, not drift: it is pinned as found and listed once for review, and every later edit
    /// is held against it.
    func testAProductNamedAfterAnEmptyPinIsAFirstSightForReview() throws {
        try write(shared + "profiles:\n  platform: \(profile)\n")
        _ = check()
        XCTAssertEqual(try storedPin().product, "")
        XCTAssertTrue(try storedPin().pinnedKeys.contains(Key.product.rawValue))

        try write(shapes[0].school)
        let first = check()
        XCTAssertFalse(first.isDrifted(.product), "a first sight is not drift")
        XCTAssertTrue(first.review.contains { $0.key == .product }, "it is listed for review")
        XCTAssertEqual(try storedPin().product, "jamf_school")
        XCTAssertTrue(try resolve().isSchool)

        try SharedConfigPin.acknowledgeFirstSightReview(
            profile: profile, shown: first.review, appSupport: appSupport)
        XCTAssertFalse(check().review.contains { $0.key == .product }, "answered once")

        try write(shapes[0].pro)
        XCTAssertTrue(check().isDrifted(.product), "a later edit is held against the pin")
        XCTAssertTrue(try resolve().isSchool, "this Mac still runs what it first saw")
    }

    /// A file that names no product is not a value to confirm over a pinned one: an emptied pin
    /// would take whatever product the file names next as a first sight (listed for review, not
    /// held), which is the hold the pin exists to give.
    func testAFileThatNamesNoProductNeverEmptiesAPinnedOne() throws {
        try write(shapes[0].pro)
        _ = check()
        XCTAssertEqual(try storedPin().product, "jamf_pro")

        try write(shared + "profiles:\n  platform: \(profile)\n")
        XCTAssertFalse(check().isDrifted(.product), "nothing to confirm: the pin still holds")
        try confirmShown()
        XCTAssertEqual(try storedPin().product, "jamf_pro", "a Confirm leaves the product alone")
        XCTAssertFalse(try resolve().isSchool, "and this Mac still runs Jamf Pro")

        try write(shapes[0].school)
        XCTAssertTrue(check().isDrifted(.product), "a product named later is held against it")
        XCTAssertFalse(try resolve().isSchool)
        XCTAssertFalse(check().review.contains { $0.key == .product }, "not a first sight")
    }

    // MARK: - Where the pin is read

    func testALookAtAnotherWorkspaceWritesNoPin() throws {
        let other = "otherws"
        let folder = root.appendingPathComponent(other, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try (shared + "profiles:\n  jamf_school: \(other)\n").write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let config = try ConfigLoader.load(from: folder.appendingPathComponent("config.yaml"))
        XCTAssertTrue(EnvironmentProfiles.resolve(
            config: config, workspace: other, appSupport: appSupport).isSchool)
        XCTAssertTrue(EnvironmentProfiles.read(
            workspace: other, under: root, appSupport: appSupport).isSchool)
        XCTAssertTrue(EnvironmentProfiles.resolve(
            config: config, workspace: other, appSupport: appSupport).isSchool)
        XCTAssertFalse(SharedConfigPin.hasPin(profile: other, appSupport: appSupport),
                       "resolve reads the pin, check is what writes it")
        XCTAssertTrue(try fileManager.contentsOfDirectory(atPath: appSupport.path).isEmpty)
    }

    func testAHotPathAsksTheCachedPinNotTheFile() throws {
        try write(shapes[0].pro)
        _ = check()
        XCTAssertFalse(try resolve().isSchool)
        let url = try XCTUnwrap(SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try fileManager.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        try write(shapes[0].school)
        XCTAssertFalse(try resolve().isSchool, "answered from the cache: the unreadable file was not read")
    }

    func testAConfirmIsSeenByTheNextResolveAtOnce() throws {
        try write(shapes[0].pro)
        _ = check()
        try write(shapes[0].school)
        XCTAssertFalse(try resolve().isSchool)
        try confirmShown()
        XCTAssertTrue(try resolve().isSchool)
    }

    // MARK: - One reader of the file's product

    func testTheRawReadAndTheDecodedReadAgreeOnEveryShape() throws {
        let cases: [(yaml: String, workspace: String, expected: EnvironmentProfiles.Product?)] = [
            ("", "ws", .jamfPro),
            ("school_cli:\n  enabled: true\n", "ws", .jamfSchool),
            ("school_cli:\n  enabled: true\n  profile: ws\n", "ws", .jamfSchool),
            ("school_cli:\n  enabled: \"true\"\n  profile: ws\n", "ws", .jamfSchool),
            ("school_cli:\n  enabled: true\n  profile: ' '\n", "ws", .jamfSchool),
            ("school_cli:\n  enabled: true\n  profile: other\n", "ws", .jamfPro),
            ("school_cli:\n  enabled: true\n  profile: 2026\n", "ws", .jamfPro),
            ("school_cli:\n  enabled: true\n  profile: 2026\n", "2026", .jamfSchool),
            ("school_cli:\n  enabled: false\n  profile: ws\n", "ws", .jamfPro),
            ("profiles:\n  jamf_pro: ws\n", "ws", .jamfPro),
            ("profiles:\n  jamf_school: ws\n", "ws", .jamfSchool),
            ("profiles:\n  protect: ws\n", "ws", .protectOnly),
            ("profiles:\n  jamf_pro: ' '\n  protect: ws\n", "ws", .protectOnly),
            ("profiles:\n  jamf_pro: 123\n", "123", .jamfPro),
            ("profiles:\n  jamf_pro: ws\n  jamf_school: ws\n", "ws", nil),
            ("profiles:\n  platform: ws\n", "ws", nil),
            ("profiles: {}\n", "ws", nil),
            ("profiles:\n  jamf_pro: ws\nschool_cli:\n  enabled: true\n", "ws", .jamfPro),
            ("profiles:\n  protect: ws\nschool_cli:\n  enabled: true\n", "ws", .protectOnly),
        ]
        for (yaml, name, expected) in cases {
            let decoded = EnvironmentProfiles.resolve(
                config: try ConfigLoader.loadFromString(yaml), workspace: name, pinned: false)
            let raw = try ConfigLoader.rawMapping(fromYAML: yaml)
            XCTAssertEqual(decoded.product, expected, "decoded: \(yaml)")
            XCTAssertEqual(EnvironmentProfiles.product(fromRaw: raw, workspace: name), expected,
                           "raw: \(yaml)")
            XCTAssertEqual(
                SharedConfigPin.current(fromYAML: yaml, profile: name)?.product,
                expected?.rawValue ?? "", "pin: \(yaml)")
        }
    }

    /// The rule is for the product only: every other key a no-product file changed still drifts,
    /// and a save that wrote such a file still confirms them.
    func testAFileThatNamesNoProductStillShowsTheOtherKeysThatChanged() throws {
        try write(shapes[0].pro + "output:\n  file_prefix: a\n")
        _ = check()
        XCTAssertEqual(try storedPin().product, "jamf_pro")

        try write(shared + "profiles:\n  other: x\noutput:\n  file_prefix: b\n")

        XCTAssertEqual(check(persist: false).drifts.map(\.key), [.filePrefix])
    }

    func testAWrittenFileThatNamesNoProductStillConfirmsTheOtherKeysItChanged() throws {
        try write(shapes[0].pro + "output:\n  file_prefix: a\n")
        _ = check()
        let written = shared + "profiles:\n  other: x\noutput:\n  file_prefix: b\n"
        try write(written)
        XCTAssertEqual(check(persist: false).drifts.map(\.key), [.filePrefix], "set up")

        SharedConfigPin.confirmWrittenConfig(
            written, at: configURL, profile: profile, appSupport: appSupport)

        XCTAssertEqual(check(persist: false).drifts.map(\.key), [])
        XCTAssertEqual(try storedPin().product, "jamf_pro", "the pinned product is kept")
    }

    /// A `profiles` value that is not a mapping names no product, as one that is empty does:
    /// the legacy keys must not turn it into Jamf Pro, which the pin would then record. A null
    /// `profiles` is absent, as the decoder reads it.
    func testAProfilesValueThatIsNotAMappingNamesNoProduct() throws {
        for yaml in ["profiles: oops\n", "profiles:\n  - ws\n", "profiles: 5\n",
                     "profiles: true\n"] {
            let raw = try ConfigLoader.rawMapping(fromYAML: yaml)
            XCTAssertNil(EnvironmentProfiles.product(fromRaw: raw, workspace: "ws"), yaml)
            XCTAssertEqual(SharedConfigPin.current(fromYAML: yaml, profile: "ws")?.product, "",
                           yaml)
        }
        let absent = try ConfigLoader.rawMapping(fromYAML: "profiles:\n")
        XCTAssertEqual(EnvironmentProfiles.product(fromRaw: absent, workspace: "ws"), .jamfPro,
                       "a null block is an absent one")
    }

    /// With a product pinned, a `profiles` that is not a mapping is no product change to confirm,
    /// so no Confirm empties the pin and a product named afterwards is still held against it.
    func testAProfilesValueThatIsNotAMappingLeavesAPinnedProductAlone() throws {
        try write(shapes[0].pro)
        _ = check()
        XCTAssertEqual(try storedPin().product, "jamf_pro")

        try write(shared + "profiles: oops\n")
        try confirmShown()
        XCTAssertEqual(try storedPin().product, "jamf_pro", "nothing emptied the pin")

        try write(shapes[0].school)
        XCTAssertEqual(check().drifts.map(\.key), [.product], "a later product is still a change")
    }

    func testAFileTheFullDecodeRejectsStillHasAPinnedProduct() throws {
        let yaml = "profiles:\n  jamf_school: ws\ncustom_eas:\n  - name: A\n    column: B\n"
            + "    type: boolean\n    true_value: true\n"
        XCTAssertThrowsError(try ConfigLoader.loadFromString(yaml))
        XCTAssertEqual(SharedConfigPin.current(fromYAML: yaml, profile: "ws")?.product, "jamf_school")
    }

    // MARK: - A change this Mac itself saved is not drift here

    func testSettingUpSchoolMovesTheMDMSlotAndConfirmsTheProductOnThisMac() throws {
        try write(shapes[0].pro)
        _ = check()
        XCTAssertNotNil(try ProfilesConfigWriter.schoolTakesTheMDMSlot(
            workspace: profile, appSupport: appSupport))
        XCTAssertTrue(try resolve().isSchool)
        XCTAssertTrue(check().drifts.isEmpty, "this Mac's own save is no drift on this Mac")
        XCTAssertEqual(try storedPin().product, "jamf_school")
    }

    func testSavingTheSingleLoginSchoolConfigConfirmsTheProductOnThisMac() throws {
        try write(shapes[1].pro)
        _ = check()
        _ = try OnboardingFlow.writeProductBlock(
            "school_cli", profile: profile, for: profile, appSupport: appSupport)
        XCTAssertTrue(try resolve().isSchool)
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertEqual(try storedPin().product, "jamf_school")
    }

    func testASchoolLoginThatIsNotTheWorkspacesOwnLeavesTheProductPinned() throws {
        try write(shapes[1].pro)
        _ = check()
        _ = try OnboardingFlow.writeProductBlock(
            "school_cli", profile: "another", for: profile, appSupport: appSupport)
        XCTAssertFalse(try resolve().isSchool, "a foreign School login is not this workspace's product")
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertEqual(try storedPin().product, "jamf_pro")
    }

    /// A peer's flip to School stays drift when this Mac saves something else: the write
    /// starts from what the file says, so it keeps the School the peer wrote and does not
    /// write back the Jamf Pro this Mac has pinned.
    func testASlotSaveSeedsTheBlockFromTheFileNotFromThePin() throws {
        try write(shapes[1].pro)
        _ = check()
        try write(shapes[1].school)
        _ = try ProfilesConfigWriter.save(
            .protect, to: "protect-login", workspace: profile, appSupport: appSupport)
        let text = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(text.contains("jamf_school"), text)
        XCTAssertFalse(text.contains("jamf_pro"), text)
        XCTAssertEqual(check().drifts.map(\.key), [.product], "still the peer's change to confirm")
        XCTAssertFalse(try resolve().isSchool)
    }

    func testAWorkspaceWrittenHereForTheSameNameConfirmsItsProductToo() throws {
        try write(shapes[0].pro)
        _ = check()
        let written = shapes[0].school
        try write(written)
        SharedConfigPin.confirmWrittenConfig(
            written, at: configURL, profile: profile, appSupport: appSupport)
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertTrue(try resolve().isSchool)
    }

    /// The sibling of the drift rule: a file this Mac writes that names no product (a `profiles`
    /// block with neither Jamf login nor Protect) leaves a pinned product alone too, since
    /// confirming it would empty the pin.
    func testAWrittenFileThatNamesNoProductLeavesAPinnedOneAlone() throws {
        try write(shapes[0].pro)
        _ = check()
        XCTAssertEqual(try storedPin().product, "jamf_pro")
        let written = shared + "profiles:\n  platform: \(profile)\n"
        try write(written)

        SharedConfigPin.confirmWrittenConfig(
            written, at: configURL, profile: profile, appSupport: appSupport)

        XCTAssertEqual(try storedPin().product, "jamf_pro", "the pin keeps its product")
    }

    /// Only while the file still holds what this Mac wrote: a peer's copy landing in between
    /// is still theirs to confirm.
    func testAPeersEditBetweenTheWriteAndTheConfirmStaysDrift() throws {
        try write(shapes[0].pro)
        _ = check()
        try write(shared + "profiles:\n  protect: \(profile)\n")
        SharedConfigPin.confirmWritten(
            EnvironmentProfiles.Product.jamfSchool.rawValue, key: .product, profile: profile,
            appSupport: appSupport)
        XCTAssertTrue(check().isDrifted(.product))
        XCTAssertEqual(try storedPin().product, "jamf_pro")
        XCTAssertFalse(try resolve().isProtectOnly)
    }

    // MARK: - Config Doctor

    func testAProductDriftIsOneRowWithTheExistingConfirm() throws {
        try write(shapes[0].pro)
        _ = check()
        try write(shapes[0].school)
        let rows = ConfigDoctorService.sharedConfigRows(profile: profile, appSupport: appSupport)
        let row = try XCTUnwrap(rows.first { $0.id == "shared_config.drift" })
        let item = try XCTUnwrap(row.items.first { $0.id == Key.product.rawValue })
        XCTAssertTrue(item.text.contains("Jamf Pro"), item.text)
        XCTAssertTrue(item.text.contains("Jamf School"), item.text)
        guard case .confirmSharedConfig(let drifts)? = item.action else {
            return XCTFail("no Confirm on the product row")
        }
        XCTAssertEqual(drifts.map(\.key), [.product])
    }

    // MARK: - A login jamf-cli knows to be School is never run as Jamf Pro

    private func schedule(_ mode: Schedule.RunMode) -> Schedule {
        Schedule(
            name: "pin", profile: profile, schedule: "manual", cadence: "custom", mode: mode,
            next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: nil, multiTarget: nil, tiers: nil, excludedProfiles: nil)
    }

    func testAPinnedProOnAJamfSchoolLoginIsRefusedThroughTheSameSeamTheCommandsUse() async throws {
        try write(shapes[0].pro)
        _ = check()
        try write(shapes[0].school)
        let school = try ProductGuardSeed.seed(profile: profile, product: "school", in: scratch)
        XCTAssertEqual(school?.product, .school)
        let config = try ConfigLoader.load(from: configURL)
        let resolved: @Sendable (String) -> ProfileAuthMethod.Resolved? = { _ in school }
        let refusal = try XCTUnwrap(CollectRouter.runRefusal(
            profile: profile, operation: "Collect", config: config, appSupport: appSupport,
            resolved: resolved))
        XCTAssertTrue(refusal.contains("is a Jamf Pro command"), refusal)
        XCTAssertTrue(refusal.contains("Jamf School profile"), refusal)
        let lines = ProductGuardLines()
        let bridge = await CLIBridge.refusesProCommand(
            profile: profile, operation: "Backup", onLine: { lines.add($0) },
            environment: EnvironmentProfiles.resolve(
                config: config, workspace: profile, appSupport: appSupport),
            resolved: resolved)
        XCTAssertEqual(bridge, "Backup is a Jamf Pro command; '\(profile)' is a Jamf School profile")
        XCTAssertEqual(lines.all, ["[error] \(bridge ?? "")"])
        // Without the pin the same file is a School workspace and runs as one.
        try forgetPin()
        XCTAssertNil(CollectRouter.runRefusal(
            profile: profile, operation: "Collect", config: config, appSupport: appSupport,
            resolved: resolved))
    }

    /// The daily backup of such a workspace is a refused run (exit 0, no retry, `[skip]`, one
    /// marked record), never the `.failed` outcome that raises "Backup failed" every day: the
    /// guard that ends a School profile's backup (#213) runs on the pinned product too.
    func testTheScheduledBackupOfThatWorkspaceIsRefusedNotFailed() async throws {
        try write(shapes[0].pro)
        _ = check()
        try write(shapes[0].school)
        try ProductGuardSeed.seed(profile: profile, product: "school", in: scratch)
        XCTAssertNotNil(CollectRouter.scheduleRunRefusal(schedule(.backup)))
        let outcome = await runSchedule(schedule(.backup), verbose: false)
        XCTAssertEqual(outcome.exitCode, 0, "\(outcome)")
        XCTAssertTrue(outcome.endsRetries, "the tick must not retry it")
        XCTAssertTrue(outcome.succeeded)
        XCTAssertFalse(outcome.ranToEnd)
        XCTAssertTrue(outcome.notRetiredReason?.contains("refused") == true, "\(outcome)")
        let runs = RunHistoryService.list(profile: profile)
        let run = try XCTUnwrap(runs.first)
        XCTAssertEqual(run.exitCode, 0)
        XCTAssertEqual(run.status, .warn, "Run History must not read a refusal as OK or failed")
        let log = try String(contentsOf: run.logURL, encoding: .utf8)
        XCTAssertTrue(log.contains("[skip] scheduled backup run skipped"), log)
        XCTAssertTrue(log.contains("Jamf School profile"), log)
        XCTAssertFalse(log.contains("scheduled backup failed"), log)
    }
}
