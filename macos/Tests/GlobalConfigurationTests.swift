import CryptoKit
import Foundation
import XCTest

final class GlobalConfigurationTests: XCTestCase {
    private func source(_ id: String = "source-a") -> ProfileRecord {
        var profile = Profile()
        profile.profileID = id
        profile.lines = [Line(id: "direct", name: "Direct", type: "direct"), Line(id: "a", name: "Same name", type: "trojan"), Line(id: "b", name: "B", type: "trojan")]
        var group = Line(id: "pool", name: "Pool", type: "selector")
        group.groupMembers = ["a", "b"]; group.groupDefault = "a"
        profile.lines.append(group)
        profile.ruleSets = [RuleSet(id: "rule", name: "Rule", type: "group", conditions: [RuleSet(id: "condition", name: "Domain", type: "manual", domains: ["example.test"])])]
        profile.scenarios = [Scenario(id: "scene", name: "Source scene", bindings: [RuleBinding(ruleSetID: "rule", lineID: "pool")], defaultLineID: "pool")]
        profile.scenarios[0].matchOrder = ["condition"]
        profile.activeScenarioID = "scene"
        return ProfileRecord(id: id, name: id, profile: profile, source: ProfileSource(url: "https://example.test/sub"), baseline: profile)
    }

    private func legacy(_ records: [ProfileRecord]) -> ProfileLibrary {
        var library = ProfileLibrary()
        library.schemaVersion = 2
        library.profiles = records
        library.groups = []; library.scenarios = []; library.activeScenarioID = ""
        library.activeProfileID = records.last!.id
        library.editingProfileID = records.first!.id
        return library
    }

    func testMobileOnlyCloudUpdatesKeepDesktopSourceIdentities() throws {
        var mobile = Profile()
        mobile.lines = [
            Line(id: "direct", name: "Direct", type: "direct"),
            Line(id: "tail", name: "Tailnet", type: "tailscale"),
        ]
        mobile.scenarios = [Scenario(id: "mobile", name: "Mobile", defaultLineID: "tail")]
        mobile.activeScenarioID = "mobile"
        let first = try ProfileLibrary().applyingCloudProfile(mobile, library: nil).validated()
        let owner = try XCTUnwrap(first.owner(ofLine: "tail")?.id)
        var loggedIn = first
        loggedIn.profiles[0].profile.tailscale.hostname = "xdial-local-node"
        loggedIn.profiles[0].profile.lines[1].tailscaleAuthenticated = true

        // Also exercise a save/reload between cloud deliveries.
        let stored = try JSONEncoder().encode(loggedIn)
        let reloaded = try JSONDecoder().decode(ProfileLibrary.self, from: stored)
        mobile.lines[1].name = "Renamed on iPhone"
        let second = try reloaded.applyingCloudProfile(mobile, library: nil).validated()
        XCTAssertEqual(second.owner(ofLine: "tail")?.id, owner)
        XCTAssertEqual(second.snapshot().lines.first { $0.id == "tail" }?.identityProfileID, owner)
        XCTAssertEqual(second.profiles[0].profile.tailscale.hostname, "xdial-local-node")
        XCTAssertEqual(second.snapshot().lines.first { $0.id == "tail" }?.name, "Renamed on iPhone")

        // A real desktop archive supplies its own ownership.
        var remote = ProfileLibrary()
        remote = try remote.applyingCloudProfile(mobile, library: nil).validated()
        let remoteData = try JSONEncoder().encode(remote)
        let adopted = try second.applyingCloudProfile(remote.snapshot(), library: remoteData).validated()
        XCTAssertEqual(adopted.owner(ofLine: "tail")?.id, remote.owner(ofLine: "tail")?.id)
        XCTAssertNotEqual(adopted.owner(ofLine: "tail")?.id, owner)
    }

    @MainActor
    func testConcurrentCloudSubscriptionAdditionsKeepBothSourcesAndOwnership() throws {
        let base = try legacy([source()]).validated()
        var local = base
        var remote = base
        try local.insert(source("offline-local"))
        try remote.insert(source("offline-remote"))
        let merged = try resolveCloudLibraries(base: base, local: local, remote: remote)

        for side in [local, remote] {
            let id = side.editingProfileID
            let expected = try XCTUnwrap(side.profiles.first { $0.id == id })
            let actual = try XCTUnwrap(merged.profiles.first { $0.id == id })
            XCTAssertEqual(actual.name, expected.name)
            XCTAssertEqual(actual.source, expected.source)
            XCTAssertEqual(actual.baseline, expected.baseline)
            XCTAssertEqual(actual.resourceIDs, expected.resourceIDs)
            for line in expected.profile.lines where line.id != "direct" {
                XCTAssertEqual(merged.owner(ofLine: line.id)?.id, id)
            }
            for rule in expected.profile.ruleSets {
                XCTAssertEqual(merged.owner(ofRule: rule.id)?.id, id)
            }
            XCTAssertEqual(merged.groupSources.filter { $0.value.profileID == id }, side.groupSources.filter { $0.value.profileID == id })
            XCTAssertEqual(merged.scenarioSources.filter { $0.value == id }, side.scenarioSources.filter { $0.value == id })
        }
    }

    @MainActor
    func testConcurrentSourceMetadataEditsMergeEvenWhenRoutingIsIdentical() throws {
        var base = try legacy([source()]).validated()
        try base.insert(source("second"))
        var local = base
        var remote = base
        local.profiles[0].name = "New local name"
        remote.profiles[1].source?.url = "https://example.test/updated"
        let merged = try resolveCloudLibraries(base: base, local: local, remote: remote)
        XCTAssertEqual(merged.profiles[0].name, "New local name")
        XCTAssertEqual(merged.profiles[1].source?.url, "https://example.test/updated")
    }

    @MainActor
    private func resolveCloudLibraries(base: ProfileLibrary, local: ProfileLibrary, remote: ProfileLibrary) throws -> ProfileLibrary {
        func archive(_ library: ProfileLibrary, updatedAt: TimeInterval) throws -> CloudConfiguration {
            CloudConfiguration(profile: library.snapshot().forCloud, library: try CloudConfiguration.encode(library),
                               settings: [:], profileUpdatedAt: updatedAt)
        }
        let baseline = try ConfigurationSync.makeRemoteSnapshot(tag: "base", configuration: archive(base, updatedAt: 10), recordModifiedAt: 10)
        let localArchive = try ConfigurationSync.makeRemoteSnapshot(tag: "local", configuration: archive(local, updatedAt: 20), recordModifiedAt: 20)
        let incoming = try ConfigurationSync.makeRemoteSnapshot(tag: "remote", configuration: archive(remote, updatedAt: 30), recordModifiedAt: 30)
        let result = try ConfigurationSync.resolve(
            state: .init(tag: baseline.tag, profileHash: baseline.profileHash, libraryHash: baseline.libraryHash,
                         entityHashes: baseline.entityHashes, syncedSettings: [:]),
            local: .init(configuration: localArchive.configuration, profileHash: localArchive.profileHash,
                         libraryHash: localArchive.libraryHash, entityHashes: localArchive.entityHashes,
                         isDefaultOnly: false, profileUpdatedAt: localArchive.profileUpdatedAt, settingsUpdatedAt: [:]),
            remote: incoming,
            validate: { _ = try local.applyingCloudProfile($0.profile, library: $0.library).validated() }
        )
        let merged: CloudConfiguration?
        if case .applyAndUpload(let archive) = result.action { merged = archive } else { merged = nil }
        let archive = try XCTUnwrap(merged, "Expected merge to apply locally and upload")
        return try local.applyingCloudProfile(archive.profile, library: archive.library).validated()
    }

    @MainActor
    func testOnlyUntouchedStarterAndTrackedPresetAreDefaultCloudLibraries() throws {
        let starter = try ProfileLibraryMigration.starterLibrary(id: "starter")
        XCTAssertTrue(try starter.isDefaultCloudLibrary(seedLedger: .init()))
        var customized = starter
        customized.scenarios = [Scenario(id: "direct-only", name: "My routing", defaultLineID: "direct")]
        customized.activeScenarioID = "direct-only"
        XCTAssertFalse(try customized.isDefaultCloudLibrary(seedLedger: .init()))

        var presetRecord = source("preset")
        presetRecord.source = nil
        var preset = try legacy([presetRecord]).validated()
        let ledger = SeedProfileLedger(entries: ["preset": .init(profileID: "preset", digest: "seed")])
        XCTAssertFalse(try preset.isDefaultCloudLibrary(seedLedger: .init()))
        XCTAssertTrue(try preset.isDefaultCloudLibrary(seedLedger: ledger))
        preset.scenarios[0].name = "Changed by user"
        XCTAssertFalse(try preset.isDefaultCloudLibrary(seedLedger: ledger))
    }

    @MainActor
    func testRestoringDefaultsRecordsItsOwnSaveTimeWithoutRedatingNonUserWrites() throws {
        let identifier = "cloud-profile-save-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: identifier))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(identifier)
        defer {
            defaults.removePersistentDomain(forName: identifier)
            try? FileManager.default.removeItem(at: directory)
        }
        let key = SymmetricKey(size: .bits256)
        let store = ProfileLibraryStore(directory: directory, keyProvider: { _ in key })
        let starter = try ProfileLibraryMigration.starterLibrary(id: "starter")
        try store.save(starter)
        var customized = starter
        customized.profiles[0].profile.lines[1].name = "Custom line"
        let changed = try store.saveTrackingCloudModification(
            customized, previousDigest: starter.canonicalCloudDigest(), recordUserModification: true, defaults: defaults,
            now: { Date(timeIntervalSince1970: 100) }
        )
        XCTAssertTrue(changed.userModification)
        XCTAssertEqual(defaults.double(forKey: ProfileLibraryStore.localProfileModifiedAtKey), 100)

        let reset = try store.saveTrackingCloudModification(
            starter, previousDigest: changed.digest, recordUserModification: true, defaults: defaults,
            now: { Date(timeIntervalSince1970: 300) }
        )
        XCTAssertTrue(reset.userModification)
        XCTAssertEqual(reset.digest, try starter.canonicalCloudDigest())
        XCTAssertEqual(try store.load(), starter)
        XCTAssertEqual(defaults.double(forKey: ProfileLibraryStore.localProfileModifiedAtKey), 300)

        let savedAgain = try store.saveTrackingCloudModification(
            starter, previousDigest: reset.digest, recordUserModification: true, defaults: defaults,
            now: { Date(timeIntervalSince1970: 350) }
        )
        XCTAssertFalse(savedAgain.userModification)
        let cloudApply = try store.saveTrackingCloudModification(
            customized, previousDigest: savedAgain.digest, recordUserModification: false, defaults: defaults,
            now: { Date(timeIntervalSince1970: 400) }
        )
        XCTAssertFalse(cloudApply.userModification)
        XCTAssertEqual(cloudApply.digest, changed.digest)

        var invalid = starter
        invalid.profiles = []
        XCTAssertThrowsError(try store.saveTrackingCloudModification(
            invalid, previousDigest: cloudApply.digest, recordUserModification: true, defaults: defaults,
            now: { Date(timeIntervalSince1970: 500) }
        ))
        XCTAssertEqual(try store.load(), customized)
        XCTAssertEqual(defaults.double(forKey: ProfileLibraryStore.localProfileModifiedAtKey), 300)
    }

    func testMobileSubscriptionSurvivesEncryptedLibraryRoundTrip() throws {
        var library = try legacy([source()]).validated()
        var draft = library.snapshot()
        let subscription = Subscription(id: "mobile", name: "Mobile", url: "https://example.test/subscription")
        draft.subscriptions = [subscription]
        draft.scenarios[0].defaultLineID = ""
        draft.scenarios[0].defaultSubscriptionID = "mobile"
        library.applyDraft(draft, editingProfileID: library.editingProfileID)
        let key = SymmetricKey(size: .bits256)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ProfileLibraryStore(directory: directory, keyProvider: { _ in key })
        try store.save(library)
        let restored = try XCTUnwrap(store.load())
        XCTAssertEqual(restored.schemaVersion, 4)
        XCTAssertEqual(restored.snapshot(), draft)
        XCTAssertEqual(restored.profiles.first?.baseline, library.profiles.first?.baseline)
        XCTAssertEqual(restored.profiles.first?.source, library.profiles.first?.source)
    }

    func testMigrationKeepsSeparateIdentitiesAndEveryReference() throws {
        let original = legacy([source(), source("source-b")])
        let result = try original.validated()
        XCTAssertEqual(result.schemaVersion, 3)
        XCTAssertTrue(result.profiles.allSatisfy { $0.profile.scenarios.isEmpty && !$0.profile.lines.contains(where: \.isGroup) })
        XCTAssertEqual(result.groups.count, 2)
        XCTAssertEqual(result.scenarios.map(\.name), ["Source scene", "Source scene"])
        XCTAssertEqual(result.activeScenarioID, result.scenarios[1].id)
        XCTAssertNotEqual(result.scenarios[0].id, result.scenarios[1].id)
        let second = result.profiles[1]
        XCTAssertEqual(result.scenarios[1].bindings[0].ruleSetID, second.profile.ruleSets[0].id)
        XCTAssertEqual(result.scenarios[1].matchOrder, second.profile.ruleSets[0].conditions.map(\.id))
        XCTAssertEqual(result.groups[1].groupDefault, second.profile.lines[1].id)
        let refreshed = try result.refreshing(profileID: second.id, incoming: source(second.id).profile)
        XCTAssertEqual(refreshed.snapshot(), result.snapshot())
    }

    func testMigrationRejectsSSIDConflictWithoutAlteringInput() throws {
        var a = source(), b = source("b")
        a.profile.scenarios[0].matchSSIDs = ["home"]
        b.profile.scenarios[0].matchSSIDs = ["home"]
        let library = legacy([a, b])
        XCTAssertThrowsError(try library.validated())
        XCTAssertEqual(library.profiles[1].profile.scenarios[0].matchSSIDs, ["home"])
    }

    func testInitialImportNamesTemplatesAndResourceOnlyImportAddsNoScene() throws {
        var library = ProfileLibrary()
        try library.insert(source())
        XCTAssertEqual(library.scenarios.last?.name, "source-a")
        XCTAssertEqual(library.groupSources["pool"]?.profileID, "source-a")
        var local = ProfileRecord.empty(named: "Local")
        local.profile = ProfileLibrary.resourcesOnly(local.profile)
        let count = library.scenarios.count
        try library.insert(local)
        XCTAssertEqual(library.scenarios.count, count)
        var multi = source("multi")
        multi.profile.scenarios.append(Scenario(id: "extra", name: "Work", defaultLineID: "direct"))
        try library.insert(multi)
        XCTAssertTrue(library.scenarios.contains { $0.name == "multi · Work" })
    }

    func testCrossSourceDraftKeepsResourceOwnershipAndIdentity() throws {
        var library = try legacy([source(), source("source-b")]).validated()
        library.profiles[1].profile.tailscale.hostname = "xdial-existing"
        let otherLine = library.profiles[1].profile.lines[1].id
        var draft = library.snapshot()
        draft.lines[draft.lines.firstIndex { $0.id == "pool" }!].groupMembers.append(otherLine)
        draft.scenarios[0].bindings[0].ruleSetID = library.profiles[1].profile.ruleSets[0].id
        draft.scenarios[0].matchOrder = []
        library.applyDraft(draft, editingProfileID: library.profiles[0].id)
        try library.validateReferences()
        XCTAssertEqual(library.owner(ofLine: otherLine)?.id, "source-b")
        XCTAssertEqual(library.snapshot().lines.first { $0.id == otherLine }?.identityHostname, "xdial-existing")
        XCTAssertTrue(library.profiles.allSatisfy { $0.profile.lines.allSatisfy { $0.identityProfileID.isEmpty } })
        XCTAssertThrowsError(try library.removingProfile("source-b"))
    }

    func testSubscriptionFetchLineIsAProtectedDependency() throws {
        var library = try legacy([source(), source("source-b")]).validated()
        let fetchLine = library.profiles[1].profile.lines.first { $0.type == "trojan" }!.id
        library.profiles[0].source?.fetchLineID = fetchLine
        try library.validateReferences()
        var dropped = library
        dropped.profiles[1].profile.lines.removeAll { $0.id == fetchLine }
        dropped.groups = dropped.groups.map { group in
            var group = group
            group.groupMembers.removeAll { $0 == fetchLine }
            if group.groupDefault == fetchLine { group.groupDefault = group.groupMembers.first ?? "" }
            return group
        }
        XCTAssertThrowsError(try dropped.validateReferences(allowEmptyGroups: true)) { error in
            XCTAssertTrue(error.localizedDescription.contains("获取线路"), error.localizedDescription)
        }
        dropped.profiles[0].source?.fetchLineID = "direct"
        XCTAssertNoThrow(try dropped.validateReferences(allowEmptyGroups: true))
    }

    func testRefreshPreservesEntireSceneChoiceProbeAndManualMembers() throws {
        var library = try legacy([source()]).validated()
        library.profiles[0].profile.lines.append(Line(id: "manual", name: "Manual", type: "trojan"))
        library.groups[0].name = "My group"; library.groups[0].groupDefault = "b"
        library.groups[0].groupURL = "https://test.example/probe"; library.groups[0].groupInterval = "9m"
        library.groups[0].groupMembers.append("manual")
        library.scenarios[0].name = "My scene"; library.scenarios[0].defaultLineID = "manual"
        library.scenarios[0].matchSSIDs = ["home"]
        let scene = library.scenarios[0]
        var incoming = source().profile
        incoming.lines.append(Line(id: "new", name: "New", type: "trojan"))
        incoming.lines[3].groupMembers = ["b", "new"]
        incoming.scenarios[0].name = "changed upstream"; incoming.scenarios[0].bindings = []
        incoming.ruleSets[0].conditions[0].domains.append("updated.example")
        let result = try library.refreshing(profileID: "source-a", incoming: incoming)
        XCTAssertEqual(result.scenarios[0], scene)
        XCTAssertEqual(result.groups[0].groupMembers, ["b", "new", "manual"])
        XCTAssertEqual(result.groups[0].groupDefault, "b")
        XCTAssertEqual(result.groups[0].name, "My group")
        XCTAssertEqual(result.groups[0].groupURL, library.groups[0].groupURL)
        XCTAssertEqual(result.groups[0].groupInterval, "9m")
        XCTAssertEqual(result.profiles[0].profile.ruleSets[0].conditions[0].domains.count, 2)
    }

    func testRemovedFixedMemberAndMatchingScopeRejectWholeRefresh() throws {
        let library = try legacy([source()]).validated()
        var incoming = source().profile
        incoming.lines[3].groupMembers = ["b"]
        XCTAssertThrowsError(try library.refreshing(profileID: "source-a", incoming: incoming))
        incoming = source().profile
        incoming.ruleSets[0].conditions = []
        XCTAssertThrowsError(try library.refreshing(profileID: "source-a", incoming: incoming))
        XCTAssertEqual(library.groups[0].groupMembers, ["a", "b"])
        XCTAssertNil(library.profiles[0].source?.updatedAt)
    }

    func testNewTemplatesAreExplicitAndRegenerationDoesNotTouchManualScene() throws {
        var library = try legacy([source()]).validated()
        let manual = Scenario(id: "manual", name: "Manual", defaultLineID: "direct")
        library.scenarios.append(manual)
        library.scenarios[0].name = "Edited"
        var incoming = source().profile
        var newGroup = incoming.lines[3]; newGroup.id = "new-group"
        incoming.lines.append(newGroup)
        incoming.scenarios.append(Scenario(id: "new-scene", name: "New", defaultLineID: "new-group"))
        library = try library.refreshing(profileID: "source-a", incoming: incoming)
        XCTAssertEqual(library.availableTemplateCount(profileID: "source-a"), 2)
        XCTAssertEqual(library.groups.count, 1)
        try library.importTemplates(profileID: "source-a")
        XCTAssertEqual(library.scenarios[0].name, "Edited")
        XCTAssertEqual(library.groups.count, 2)
        try library.importTemplates(profileID: "source-a", replacing: true)
        XCTAssertEqual(library.scenarios[0].name, "source-a · Source scene")
        XCTAssertEqual(library.scenarios.first { $0.id == "manual" }, manual)
        XCTAssertEqual(library.availableTemplateCount(profileID: "source-a"), 0)
    }

    func testDetachedGroupKeepsMembersAndExplicitReattachmentMerges() throws {
        var library = try legacy([source()]).validated()
        try library.setGroupFollowsSource("pool", enabled: false)
        var incoming = source().profile
        incoming.lines.append(Line(id: "c", name: "C", type: "trojan"))
        incoming.lines[3].groupMembers = ["a", "c"]
        library = try library.refreshing(profileID: "source-a", incoming: incoming)
        XCTAssertEqual(library.groups[0].groupMembers, ["a", "b"])
        try library.setGroupFollowsSource("pool", enabled: true)
        XCTAssertEqual(library.groups[0].groupMembers, ["a", "c"])
    }

    func testNewSourceObjectCannotReplaceAnIndependentLocalResource() throws {
        var library = try legacy([source()]).validated()
        library.profiles[0].profile.lines.append(Line(id: "new", name: "Local", type: "trojan"))
        var incoming = source().profile
        incoming.lines.append(Line(id: "new", name: "Remote", type: "trojan"))
        incoming.lines[3].groupMembers.append("new")
        library = try library.refreshing(profileID: "source-a", incoming: incoming)
        XCTAssertEqual(library.owner(ofLine: "new")?.profile.lines.first { $0.id == "new" }?.name, "Local")
        XCTAssertNotEqual(library.groups[0].groupMembers.last, "new")
        let again = try library.refreshing(profileID: "source-a", incoming: incoming)
        XCTAssertEqual(library.snapshot(), again.snapshot())
    }

    func testLocalCopiesKeepContentAndSurviveRefreshWithoutChangingSourceOrRouting() throws {
        var record = source()
        record.profile.lines[1].trojanPassword = "test-secret"
        record.profile.lines[1].nativeOptions = .object(["tls": .object(["enabled": .bool(true)])])
        record.profile.ruleSets[0].conditions.append(RuleSet(id: "nested", name: "Nested", type: "group", conditions: [
            RuleSet(id: "leaf", name: "Leaf", type: "url", url: "https://example.test/rules", fetchLineID: "a")
        ]))
        record.baseline = record.profile
        var library = try legacy([record]).validated()
        let original = library
        var draft = library.snapshot()
        let lineID = try XCTUnwrap(draft.copyLine("a", suffix: " 副本"))
        let ruleID = try XCTUnwrap(draft.copyRule("rule", suffix: " 副本"))
        let secondID = try XCTUnwrap(draft.copyLine("a", suffix: " 副本"))
        XCTAssertNil(draft.copyLine("direct", suffix: " 副本"))
        XCTAssertNil(draft.copyLine("pool", suffix: " 副本"))
        library.applyDraft(draft, editingProfileID: record.id)
        let copiedLine = try XCTUnwrap(library.owner(ofLine: lineID)?.profile.lines.first { $0.id == lineID })
        XCTAssertEqual(copiedLine.trojanPassword, "test-secret")
        XCTAssertEqual(copiedLine.nativeOptions, record.profile.lines[1].nativeOptions)
        XCTAssertTrue(copiedLine.identityProfileID.isEmpty)
        XCTAssertFalse(copiedLine.verified)
        XCTAssertEqual(library.snapshot().lines.first { $0.id == secondID }?.name, "Same name 副本 2")
        let copiedRule = try XCTUnwrap(library.owner(ofRule: ruleID)?.profile.ruleSets.first { $0.id == ruleID })
        func IDs(_ rule: RuleSet) -> Set<String> { Set([rule.id]).union(rule.conditions.flatMap { IDs($0) }) }
        XCTAssertTrue(IDs(copiedRule).isDisjoint(with: IDs(record.profile.ruleSets[0])))
        XCTAssertEqual(copiedRule.conditions[1].conditions[0].fetchLineID, "a")
        XCTAssertEqual(library.profiles[0].baseline, original.profiles[0].baseline)
        XCTAssertEqual(library.scenarios, original.scenarios)
        XCTAssertEqual(library.groups, original.groups)
        var incoming = record.profile
        incoming.lines[1].trojanPassword = "upstream-changed"
        incoming.ruleSets[0].conditions[0].domains = ["updated.test"]
        library = try library.refreshing(profileID: record.id, incoming: incoming)
        XCTAssertEqual(library.owner(ofLine: lineID)?.profile.lines.first { $0.id == lineID }, copiedLine)
        XCTAssertEqual(library.owner(ofRule: ruleID)?.profile.ruleSets.first { $0.id == ruleID }, copiedRule)
        XCTAssertEqual(try library.validated(), library)
    }

    func testImplicitFixedSelectionSurvivesSourceReorderAndRejectsRemoval() throws {
        var library = try legacy([source()]).validated()
        library.groups[0].groupDefault = ""
        var incoming = source().profile
        incoming.lines[3].groupMembers = ["b", "a"]
        let result = try library.refreshing(profileID: "source-a", incoming: incoming)
        XCTAssertEqual(result.groups[0].groupDefault, "a")
        incoming.lines[3].groupMembers = ["b"]
        XCTAssertThrowsError(try library.refreshing(profileID: "source-a", incoming: incoming))
    }

    func testSourceRefreshCannotInvalidateLocallySelectedAutomaticMode() throws {
        var library = try legacy([source()]).validated()
        library.groups[0].type = "urltest"; library.groups[0].groupDefault = ""
        var incoming = source().profile
        incoming.lines[3].groupMembers.append("direct")
        XCTAssertThrowsError(try library.refreshing(profileID: "source-a", incoming: incoming))
    }

    func testCycleAndStaleSelectionAreRejected() throws {
        var library = try legacy([source()]).validated()
        library.groups[0].groupMembers.append("pool")
        XCTAssertThrowsError(try library.validated())
        library.groups[0].groupMembers.removeLast()
        library.activeScenarioID = "missing"
        XCTAssertThrowsError(try library.validated())
    }

    func testEncryptedMigrationKeepsRecoverableOriginalExactlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = SymmetricKey(size: .bits256)
        let old = legacy([source(), source("source-b")])
        let encrypted = try XCTUnwrap(AES.GCM.seal(JSONEncoder().encode(old), using: key,
            authenticating: Data("XDial Profile Library v1".utf8)).combined)
        try encrypted.write(to: directory.appendingPathComponent("profiles.enc"))
        let store = ProfileLibraryStore(directory: directory, keyProvider: { _ in key })
        let migrated = try XCTUnwrap(store.load())
        XCTAssertEqual(migrated.schemaVersion, 3)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("profiles.enc")), encrypted)
        try store.save(migrated); try store.save(migrated)
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("profiles-before-global-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), encrypted)
        XCTAssertEqual(try store.load(), migrated)
    }
}
