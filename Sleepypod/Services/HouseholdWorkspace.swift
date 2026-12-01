import Foundation
import FreeSleepKit
import LocalAuthentication
import Observation

@MainActor @Observable final class HouseholdWorkspace {
    private(set) var active: Bool
    private(set) var session: HouseholdSession?
    private(set) var preferences: HouseholdPreferencesResponse?
    private(set) var routines: HouseholdRoutinesResponse?
    private(set) var devices: [HouseholdDevice] = []
    private(set) var invitations: [HouseholdInvitation] = []
    private(set) var busy = false
    private(set) var error: String?
    private(set) var notice: String?
    private(set) var state = HouseholdVaultState()
    private(set) var temperature: PersonalTemperatureWorkspace?
    private(set) var publication: PersonalRoutineWorkspace?
    private(set) var arrangement: ArrangementReviewWorkspace?
    private(set) var history: PersonalHistoryWorkspace?
    private(set) var offlineLibrary: PersonalOfflineLibraryWorkspace?
    private(set) var personalHealth: PersonalHealthWorkspace?
    private(set) var personalReports: PersonalReportWorkspace?
    private(set) var learning: PersonalLearningWorkspace?
    private(set) var journal: PersonalJournalWorkspace?
    private(set) var experiments: ComfortExperimentWorkspace?
    private var experimentConnection: PersonalBedConnection?
    private(set) var quiet: PersonalQuietWorkspace?
    private(set) var maintenance: ArrangementMaintenanceWorkspace?
    private(set) var maintenanceChecking = false
    private(set) var recoveryBusy: UUID?
    private let offlineStore: PersonalOfflineLibraryStore
    private let healthSnapshots: PrivateSnapshotStore?
    private let reportSnapshots: PrivateSnapshotStore?
    private let vault: any HouseholdVault
    private let defaults: UserDefaults
    private let client: @Sendable (URL) -> any HouseholdTransport
    private let personalClient: @Sendable (PersonalBedConnection) -> any PersonalBedTransport
    private let routineClient: @Sendable (PersonalBedConnection) -> any PersonalRoutineTransport
    private let arrangementClient: @Sendable (PersonalBedConnection) -> any ArrangementReviewTransport
    private let historyClient: @Sendable (PersonalBedConnection) -> any PersonalHistoryTransport
    private let learningClient: @Sendable (PersonalBedConnection) -> any PersonalLearningTransport
    private let quietClient: @Sendable (PersonalBedConnection) -> any PersonalQuietTransport
    private let experimentClient: @Sendable (PersonalBedConnection) -> any ComfortExperimentTransport
    private let experimentNow: @MainActor () -> Date
    private let journalClient: @Sendable (PersonalBedConnection) -> any PersonalJournalTransport
    private let maintenanceClient: @Sendable (PersonalBedConnection) -> any ArrangementMaintenanceTransport
    private let reportClient: @MainActor (URL, String, MorningReportScope) throws -> any MorningReportSharingTransport
    private let capability: @MainActor () async throws -> Bool
    private var ownerGateScope: [String]?
    private let ownerEndpoint: @MainActor () -> URL?
    private let ownerKey: @MainActor (URL) -> String
    private let secret: @MainActor () throws -> String
    private var generation = 0
    private var storageLoaded = false
    private var foreground = true
    let routes: PersonalRouteWorkspace

    init(vault: any HouseholdVault = HouseholdKeychainVault(), offlineStore: PersonalOfflineLibraryStore = .init(),
         routeRead: @escaping PersonalRouteWorkspace.Read = { try await PersonalRouteClient().read(endpoint: $0, token: $1) },
         healthSnapshots: PrivateSnapshotStore? = nil, reportSnapshots: PrivateSnapshotStore? = nil, defaults: UserDefaults = .standard,
         client: @escaping @Sendable (URL) -> any HouseholdTransport = { HouseholdHTTPClient(endpoint: $0) },
         personalClient: @escaping @Sendable (PersonalBedConnection) -> any PersonalBedTransport = { PersonalBedHTTPClient(connection: $0) },
         routineClient: @escaping @Sendable (PersonalBedConnection) -> any PersonalRoutineTransport = { PersonalRoutineHTTPClient(connection: $0) },
         arrangementClient: @escaping @Sendable (PersonalBedConnection) -> any ArrangementReviewTransport = { ArrangementReviewHTTPClient(connection: $0) },
         historyClient: @escaping @Sendable (PersonalBedConnection) -> any PersonalHistoryTransport = { PersonalHistoryHTTPClient(connection: $0) },
         learningClient: @escaping @Sendable (PersonalBedConnection) -> any PersonalLearningTransport = { PersonalLearningHTTPClient(connection: $0) },
         journalClient: @escaping @Sendable (PersonalBedConnection) -> any PersonalJournalTransport = { PersonalJournalHTTPClient(connection: $0) },
         experimentClient: @escaping @Sendable (PersonalBedConnection) -> any ComfortExperimentTransport = { ComfortExperimentHTTPClient(account: .personal($0)) },
         experimentNow: @escaping @MainActor () -> Date = { .now },
         quietClient: @escaping @Sendable (PersonalBedConnection) -> any PersonalQuietTransport = { PersonalQuietHTTPClient(connection: $0) },
         maintenanceClient: @escaping @Sendable (PersonalBedConnection) -> any ArrangementMaintenanceTransport = { ArrangementMaintenanceHTTPClient(connection: $0) },
         reportClient: @escaping @MainActor (URL, String, MorningReportScope) throws -> any MorningReportSharingTransport = {
             try MorningReportHTTPClient(endpoint: $0, token: $1, scope: $2)
         },
         capability: @escaping @MainActor () async throws -> Bool = { try await HouseholdPreparationCapability.load() },
         ownerEndpoint: @escaping @MainActor () -> URL? = { OwnerConnection.endpoint },
         ownerKey: @escaping @MainActor (URL) -> String = { UnifiedRuntime.savedKey(for: $0.absoluteString) },
         secret: @escaping @MainActor () throws -> String = { try HouseholdKeychainVault.secret() }) {
        self.offlineStore = offlineStore
        self.healthSnapshots = healthSnapshots
        self.reportSnapshots = reportSnapshots
        self.vault = vault; self.defaults = defaults; self.client = client; self.personalClient = personalClient; self.routineClient = routineClient
        self.arrangementClient = arrangementClient; self.historyClient = historyClient; self.maintenanceClient = maintenanceClient
        self.experimentClient = experimentClient; self.experimentNow = experimentNow
        self.reportClient = reportClient
        self.learningClient = learningClient; self.journalClient = journalClient; self.quietClient = quietClient
        self.capability = capability; self.ownerEndpoint = ownerEndpoint; self.ownerKey = ownerKey; self.secret = secret
        routes = PersonalRouteWorkspace(read: routeRead)
        active = defaults.bool(forKey: PersonalWorkspaceBoundary.preferenceKey)
        do { state = try vault.load(); storageLoaded = true } catch { self.error = HouseholdFailure.storage.localizedDescription }
    }
    var selected: HouseholdConnectionRecord? { state.connections.first { $0.id == state.selected } }
    var pending: HouseholdPendingRequest? { selected?.pending }
    var needsDraftReview: Bool {
        (selected?.draftPreferencesRevision != nil && selected?.draftPreferencesRevision != preferences?.revision)
            || (selected?.draftRoutinesRevision != nil && selected?.draftRoutinesRevision != routines?.revision)
    }
    var requiresMaintenance: Bool { maintenanceChecking || maintenance.map { $0.entered || !$0.loaded } == true }
    var maySave: Bool { active && foreground && !requiresMaintenance && session != nil && !busy && pending == nil && preferences != nil && routines != nil && !needsDraftReview }
    func reviewDrafts(keep: Bool) {
        guard pending == nil, let record = selected, let preferences, let routines else { return }
        do {
            try update(record.id) {
                if keep {
                    if $0.draftPreferences != nil { $0.draftPreferencesRevision = preferences.revision }
                    if $0.draftRoutines != nil { $0.draftRoutinesRevision = routines.revision }
                } else {
                    $0.draftPreferences = nil; $0.draftRoutines = nil
                    $0.draftPreferencesRevision = nil; $0.draftRoutinesRevision = nil
                }
            }
        } catch { self.error = HouseholdFailure.storage.localizedDescription }
    }
    var savedConnections: [HouseholdConnectionRecord] { state.connections }
    var ownerSetupReady: Bool { ownerGateScope != nil && ownerGateScope == Array(OwnerConnection.revision.prefix(4)) }
    func checkOwnerPreparation() async {
        let context = Array(OwnerConnection.revision.prefix(4))
        ownerGateScope = nil
        if (try? await capability()) == true, context == Array(OwnerConnection.revision.prefix(4)) { ownerGateScope = context }
    }
    var canReturnToOwner: Bool { ownerEndpoint().map { !ownerKey($0).isEmpty } == true }
    var draftPreferences: HouseholdPreferences { selected?.draftPreferences ?? preferences?.preferences ?? .blank }
    var draftRoutines: [HouseholdRoutine] { selected?.draftRoutines ?? routines?.routines ?? [] }
    /// Explicit reload also clears a retained conflict draft, without touching preferences or receipts.
    func discardRetainedRoutineDraft() -> Bool {
        guard maySave, let record = selected else { return false }
        do {
            try update(record.id) { $0.draftRoutines = nil; $0.draftRoutinesRevision = nil }
            return true
        } catch { self.error = HouseholdFailure.storage.localizedDescription; return false }
    }

    func enter() {
        generation += 1; active = true
        defaults.set(true, forKey: PersonalWorkspaceBoundary.preferenceKey)
        defaults.set(UUID().uuidString, forKey: "household.boundaryRevision")
        UnifiedRuntime.suspendPersonalBackgroundWork()
        OwnerConnection.session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        clearVisible()
        try? loadStorageIfNeeded()
        configureOfflineLibrary()
    }
    /// Returning to a retained installation-owner key requires the device owner's authentication.
    func returnToOwner(authenticate: (() async throws -> Bool)? = nil) async {
        guard !busy, !requiresMaintenance, canReturnToOwner else { return }
        do {
            let accepted: Bool
            if let authenticate { accepted = try await authenticate() }
            else { accepted = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Return to this iPhone’s existing Pod owner connection") }
            guard accepted else { return }
            generation += 1; clearVisible(); active = false
            defaults.set(UUID().uuidString, forKey: "household.boundaryRevision")
            defaults.set(false, forKey: PersonalWorkspaceBoundary.preferenceKey)
        } catch { self.error = "Owner authentication was not completed. Personal preparation remains open." }
    }
    func signOut() {
        generation += 1; clearVisible()
        do { var next = state; next.selected = nil; try persist(next) } catch { self.error = error.localizedDescription }
    }
    func select(_ id: UUID) async {
        guard active, !busy, state.connections.contains(where: { $0.id == id }) else { return }
        generation += 1; clearVisible()
        do { var next = state; next.selected = id; try persist(next); await refresh() } catch { self.error = error.localizedDescription }
    }

    func start(address: String, name: String, deviceName: String, invitation: String?, sourceSide: Side = .left) async {
        guard active, !busy, pending == nil, storageLoaded else { return }
        do {
            let endpoint = try HouseholdHTTPClient.endpoint(address)
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines), deviceName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard HouseholdValidation.name(name), HouseholdValidation.name(deviceName) else { throw HouseholdFailure.invalid }
            let deviceSecret = try secret()
            guard HouseholdValidation.secret(deviceSecret) else { throw HouseholdFailure.storage }
            let request: HouseholdPendingRequest
            if let invitation {
                guard HouseholdValidation.secret(invitation) else { throw HouseholdFailure.invitation }
                request = .init(kind: .join, body: try HouseholdRequestBody.data([
                    "invitation": invitation, "deviceSecret": deviceSecret, "deviceName": deviceName, "displayName": name
                ]))
            } else {
                guard ownerSetupReady, endpoint == ownerEndpoint(), !ownerKey(endpoint).isEmpty else { throw HouseholdFailure.forbidden }
                request = .init(kind: .setup, body: try HouseholdRequestBody.data([
                    "requestId": UUID().uuidString, "displayName": name, "deviceName": deviceName, "deviceSecret": deviceSecret,
                    "currentMode": "solo-anywhere", "sourceSide": sourceSide.rawValue, "acknowledgeExistingOwner": true
                ]))
            }
            // Store the generated key and exact request before the first network effect.
            let record = HouseholdConnectionRecord(id: UUID(), endpoint: endpoint, deviceSecret: deviceSecret, pending: request)
            var next = state; next.connections.append(record); next.selected = record.id
            try persist(next); generation += 1; clearVisible()
            await retryPending()
        } catch { self.error = (error as? HouseholdFailure ?? .invalid).localizedDescription }
    }

    func refresh() async {
        guard active, foreground, !busy, !routes.busy else { return }
        if let maintenance, maintenance.entered { await maintenance.refresh(); return }
        do { try loadStorageIfNeeded() } catch { return }
        if selected?.verifiedRoutes?.enabled == true, !routes.editing {
            guard await recoverPersonalConnection() else { return }
        }
        guard let record = selected else { return }
        configureOfflineLibrary()
        let operation = generation; busy = true; error = nil
        maintenanceChecking = session?.capabilities.arrangementMaintenance == true
        defer { if operation == generation { busy = false; maintenanceChecking = false } }
        do {
            let value: HouseholdSession = try await read("household/session", record: record)
            try value.validate(); try check(operation, record.id)
            if let previous = record.identity, previous.identity != value.identity { throw HouseholdFailure.changedIdentity }
            if record.offlineBlocked == true || (record.identity != nil && record.identity != value) { try withdrawOfflineLibrary(record.id) }
            if session != value { arrangement?.invalidate(); arrangement = nil; history?.invalidate(); history = nil; learning?.invalidate(); learning = nil; journal?.invalidate(); journal = nil }
            if let quiet, quiet.connection.session != value { quiet.invalidate(); self.quiet = nil }
            session = value
            try update(record.id) { saved in
                saved.identity = value; saved.offlineBlocked = false
                if saved.pending?.kind == .setup || saved.pending?.kind == .join { saved.pending = nil }
            }
            configureOfflineLibrary()
            configureMaintenance(record: record, session: value)
            if let maintenance {
                await maintenance.refresh(); try check(operation, record.id)
                guard maintenance.loaded, !maintenance.entered else { clearOrdinary(preservingQuiet: !maintenance.entered); return }
            }
            let personal: HouseholdPreferencesResponse = try await read("me/preferences", record: record)
            try personal.validate(for: value); try check(operation, record.id)
            let week: HouseholdRoutinesResponse = try await read("me/routines", record: record)
            try week.validate(for: value); try check(operation, record.id)
            struct Devices: Decodable { let devices: [HouseholdDevice] }
            struct Invitations: Decodable { let invitations: [HouseholdInvitation] }
            let paired: Devices = try await read("household/devices", record: record)
            try paired.devices.forEach { try $0.validate() }
            guard Set(paired.devices.map(\.id)).count == paired.devices.count, paired.devices.filter(\.current).count == 1 else { throw HouseholdFailure.invalid }
            let invited: Invitations = try await read("household/invitations", record: record)
            try invited.invitations.forEach { try $0.validate() }; try check(operation, record.id)
            guard Set(invited.invitations.map(\.id)).count == invited.invitations.count else { throw HouseholdFailure.invalid }
            if routines != week { publication?.discardReview() }
            if preferences != personal || routines != week { arrangement?.discardReview() }
            preferences = personal; routines = week; devices = paired.devices; invitations = invited.invitations
            configureTemperature(record: record, session: value, unit: personal.preferences.displayUnit == "C" ? .celsius : .fahrenheit)
            configurePublication(record: record, session: value)
            configureArrangement(record: record, session: value)
            configureHistory(record: record, session: value)
            configureLearning(record: record, session: value)
            configureJournal(record: record, session: value)
            configureExperiments(record: record, session: value)
            configureQuiet(record: record, session: value)
            notice = pending == nil ? "Personal account refreshed. Routine drafts do not run the bed." : "Saved state refreshed. An earlier request still needs review; retrying uses the same request."
        } catch {
            guard foreground, operation == generation else { return }
            let failure = error as? HouseholdFailure ?? .invalid
            clearVisible(preservingQuiet: [.uncertain, .rateLimited].contains(failure))
            if [.uncertain, .rateLimited].contains(failure) { configureOfflineLibrary() }
            else { try? withdrawOfflineLibrary(record.id) }
            if failure == .authentication, record.identity != nil { try? forget(record.id) }
            self.error = failure.localizedDescription
        }
    }

    func savePreferences(_ value: HouseholdPreferences) async {
        guard maySave, let session, let preferences, let record = selected else { return }
        do {
            try value.validate()
            var body = HouseholdRequestBody.context(session)
            body["expectedRevision"] = preferences.revision; body["preferences"] = try HouseholdRequestBody.object(value)
            try update(record.id) { $0.draftPreferences = value; $0.draftPreferencesRevision = preferences.revision }
            try prepare(.init(kind: .preferences, body: HouseholdRequestBody.data(body)))
            await retryPending()
        } catch { self.error = error.localizedDescription }
    }
    func saveRoutines(_ value: [HouseholdRoutine]) async {
        guard maySave, let session, let routines, let record = selected else { return }
        do {
            try HouseholdRoutine.validate(value)
            var body = HouseholdRequestBody.context(session)
            body["expectedRevision"] = routines.revision; body["routines"] = try HouseholdRequestBody.object(value)
            try update(record.id) { $0.draftRoutines = value; $0.draftRoutinesRevision = routines.revision }
            try prepare(.init(kind: .routines, body: HouseholdRequestBody.data(body)))
            await retryPending()
        } catch { self.error = error.localizedDescription }
    }
    func invite(kind: String, minutes: Int = 60) async {
        guard maySave, let session, ["new_person", "own_device"].contains(kind),
              kind != "new_person" || session.capabilities.manageInvitations else { return }
        do {
            var body = HouseholdRequestBody.context(session)
            body["kind"] = kind; body["invitation"] = try secret(); body["expiresInMinutes"] = minutes
            try prepare(.init(kind: .invitation, body: HouseholdRequestBody.data(body))); await retryPending()
        } catch { self.error = error.localizedDescription }
    }
    func revoke(invitationId: String? = nil, deviceId: String? = nil) async {
        guard maySave, let session, (invitationId == nil) != (deviceId == nil) else { return }
        do {
            if let deviceId {
                guard devices.count > 1, devices.contains(where: { $0.id == deviceId }) else { throw HouseholdFailure.forbidden }
            }
            if let invitationId {
                guard invitations.contains(where: { $0.id == invitationId && $0.status == "pending" }) else { throw HouseholdFailure.invitation }
            }
            var body = HouseholdRequestBody.context(session)
            body[invitationId == nil ? "deviceId" : "invitationId"] = invitationId ?? deviceId
            try prepare(.init(kind: invitationId == nil ? .revokeDevice : .revokeInvitation, body: HouseholdRequestBody.data(body)))
            await retryPending()
        } catch { self.error = error.localizedDescription }
    }
    func invitationCode(_ id: String) -> String? {
        guard invitations.contains(where: { $0.id == id && $0.status == "pending" }) else { return nil }
        return selected?.invitationSecrets[id]
    }

    /// A manual retry reuses the durable request and credential; never rotate after an unknown result.
    func retryPending() async {
        guard active, foreground, !requiresMaintenance, !busy, let record = selected, let pending = record.pending else { return }
        let operation = generation; busy = true; error = nil; notice = nil
        defer { if operation == generation { busy = false } }
        do {
            let token: String? = pending.kind == .join ? nil : pending.kind == .setup ? ownerKey(record.endpoint) : record.deviceSecret
            guard pending.kind != .setup || token?.isEmpty == false else { throw HouseholdFailure.authentication }
            let data = try await client(record.endpoint).send(path: pending.path, method: pending.method, token: token, body: pending.body)
            try check(operation, record.id)
            try accept(data, pending: pending, record: record)
            busy = false
            await refresh()
        } catch {
            guard operation == generation else { return }
            let failure = error as? HouseholdFailure ?? .uncertain
            // Definitive rejections may be reviewed and corrected. Transport/decode uncertainty stays durable.
            if [.conflict, .forbidden, .invitation, .rateLimited, .unavailable].contains(failure) {
                try? update(record.id) { $0.pending = nil }
            }
            if failure == .authentication || failure == .changedIdentity || failure == .conflict { clearVisible() }
            if failure == .authentication, record.identity != nil { try? forget(record.id) }
            self.error = failure.localizedDescription
        }
    }

    private func accept(_ data: Data, pending: HouseholdPendingRequest, record: HouseholdConnectionRecord) throws {
        let decoder = JSONDecoder()
        switch pending.kind {
        case .setup, .join:
            let value = try decoder.decode(HouseholdSession.self, from: data); try value.validate()
            if let previous = record.identity, value.identity != previous.identity { throw HouseholdFailure.changedIdentity }
            try update(record.id) { $0.identity = value; $0.pending = nil }
        case .preferences:
            guard let session else { throw HouseholdFailure.changedIdentity }
            let value = try decoder.decode(HouseholdPreferencesResponse.self, from: data); try value.validate(for: session)
            guard value.preferences == record.draftPreferences else { throw HouseholdFailure.uncertain }
            try update(record.id) { $0.pending = nil; $0.draftPreferences = nil; $0.draftPreferencesRevision = nil }
        case .routines:
            guard let session else { throw HouseholdFailure.changedIdentity }
            let value = try decoder.decode(HouseholdRoutinesResponse.self, from: data); try value.validate(for: session)
            guard value.routines == record.draftRoutines, value.status == "draft_only" else { throw HouseholdFailure.uncertain }
            try update(record.id) { $0.pending = nil; $0.draftRoutines = nil; $0.draftRoutinesRevision = nil }
        case .invitation:
            let value = try decoder.decode(HouseholdInvitationReceipt.self, from: data)
            let original = try JSONSerialization.jsonObject(with: pending.body) as? [String: Any]
            guard value.id == original?["requestId"] as? String, value.invitation == original?["invitation"] as? String,
                  value.kind == original?["kind"] as? String, SensorObservation.date(value.expiresAt) != nil else { throw HouseholdFailure.uncertain }
            try update(record.id) { $0.pending = nil; $0.invitationSecrets[value.id] = value.invitation }
        case .revokeInvitation, .revokeDevice:
            struct Receipt: Decodable { let revoked: Bool }
            guard try decoder.decode(Receipt.self, from: data).revoked else { throw HouseholdFailure.uncertain }
            let original = try JSONSerialization.jsonObject(with: pending.body) as? [String: Any]
            if pending.kind == .revokeDevice, devices.contains(where: { $0.current && $0.id == original?["deviceId"] as? String }) {
                try forget(record.id); clearVisible()
                notice = "This device has been revoked. Personal preparation remains open."
            } else {
                try update(record.id) {
                    $0.pending = nil
                    if let identifier = original?["invitationId"] as? String { $0.invitationSecrets.removeValue(forKey: identifier) }
                }
            }
        }
    }
    private func forget(_ id: UUID) throws {
        try withdrawOfflineLibrary(id)
        var next = state
        if let record = next.connections.first(where: { $0.id == id }), let identity = record.identity {
            try BedtimeRitualConnection.removePersonalData(record: record)
            try PersonalHealthWorkspace.removeLocalData(for: PersonalHealthIdentity(session: identity), snapshots: healthSnapshots)
            try PersonalReportWorkspace.removeLocalData(for: PersonalHealthIdentity(session: identity), snapshots: reportSnapshots)
            var tombstones = next.controlTombstones ?? []
            for attempt in record.personalControls ?? [] where attempt.needsReview {
                let tombstone = PersonalControlTombstone(identity: identity.identity, requestId: attempt.id,
                    expiresAt: attempt.request.expiresAt, unresolvedState: attempt.receipt?.state ?? "awaiting")
                try tombstone.validate()
                if !tombstones.contains(where: { $0.id == tombstone.id }) { tombstones.append(tombstone) }
            }
            next.controlTombstones = tombstones
            var publications = next.publicationTombstones ?? []
            for attempt in record.personalPublications ?? [] where attempt.unresolved {
                let marker = PersonalRoutineTombstone(identity: identity.identity, requestId: attempt.id,
                    expiresAt: attempt.request.expiresAt, unresolvedState: attempt.receipt?.scheduler ?? "awaiting")
                try marker.validate()
                if !publications.contains(where: { $0.id == marker.id }) { publications.append(marker) }
            }
            next.publicationTombstones = publications
        }
        next.connections.removeAll { $0.id == id }
        if next.selected == id { next.selected = nil }
        try persist(next)
    }
    private func prepare(_ request: HouseholdPendingRequest) throws {
        guard active, let record = selected, record.pending == nil else { throw HouseholdFailure.uncertain }
        try update(record.id) { $0.pending = request }
    }
    private func read<Value: Decodable>(_ path: String, record: HouseholdConnectionRecord) async throws -> Value {
        let data = try await client(record.endpoint).send(path: path, method: "GET", token: record.deviceSecret, body: nil)
        return try JSONDecoder().decode(Value.self, from: data)
    }
    private func check(_ operation: Int, _ id: UUID) throws {
        guard active, foreground, operation == generation, state.selected == id, !Task.isCancelled else { throw HouseholdFailure.changedIdentity }
    }
    private func update(_ id: UUID, change: (inout HouseholdConnectionRecord) throws -> Void) throws {
        var next = state
        guard let index = next.connections.firstIndex(where: { $0.id == id }) else { throw HouseholdFailure.changedIdentity }
        try change(&next.connections[index]); try persist(next)
    }
    /// Retry an initially locked vault without replacing saved identity or receipts on failure.
    private func loadStorageIfNeeded() throws {
        guard !storageLoaded else { return }
        do {
            let saved = try vault.load()
            state = saved; storageLoaded = true; error = nil
        } catch {
            self.error = HouseholdFailure.storage.localizedDescription
            throw HouseholdFailure.storage
        }
    }
    private func persist(_ next: HouseholdVaultState) throws {
        guard storageLoaded else { throw HouseholdFailure.storage }
        do { try vault.save(next); state = next } catch { throw HouseholdFailure.storage }
    }
    private func clearVisible(preservingQuiet: Bool = false, preservingRoutes: Bool = false) {
        if !preservingRoutes { routes.invalidate() }
        personalReports?.invalidate(); personalReports = nil
        personalHealth?.invalidate(); personalHealth = nil
        offlineLibrary?.invalidate(); offlineLibrary = nil
        maintenance?.invalidate(); maintenance = nil; maintenanceChecking = false
        clearOrdinary(preservingQuiet: preservingQuiet)
        session = nil; busy = false; error = nil; notice = nil; recoveryBusy = nil
    }
    /// Dispose assigned controls and private editors without losing an unresolved maintenance operation.
    private func clearOrdinary(preservingQuiet: Bool = false) {
        personalReports?.invalidate(); personalReports = nil
        if preservingQuiet {
            quiet?.suspend(); experiments?.suspend()
        } else {
            quiet?.invalidate(); quiet = nil; experiments?.invalidate(); experiments = nil; experimentConnection = nil
        }
        personalHealth?.invalidate(); personalHealth = nil
        temperature?.invalidate(); temperature = nil
        publication?.invalidate(); publication = nil
        arrangement?.invalidate(); arrangement = nil
        history?.invalidate(); history = nil
        learning?.invalidate(); learning = nil; journal?.invalidate(); journal = nil
        preferences = nil; routines = nil; devices = []; invitations = []
    }

    var mayEditPersonalRoutes: Bool {
        active && foreground && !busy && !routes.busy && !requiresMaintenance && pending == nil
            && selected?.identity != nil && selected?.offlineBlocked != true
    }

    func enrollPersonalRoutes(home: String, away: String) async {
        guard mayEditPersonalRoutes, let record = selected else { return }
        let operation = generation
        await routes.enroll(record: record, home: home, away: away, isCurrent: { [weak self] in
            self?.routeIsCurrent(record, operation: operation) == true
        }, save: { [weak self] profile in
            guard let self, self.routeIsCurrent(record, operation: operation) else { throw HouseholdFailure.changedIdentity }
            try self.update(record.id) { $0.verifiedRoutes = profile }
        })
    }

    func setPersonalRoutesEnabled(_ enabled: Bool) {
        guard mayEditPersonalRoutes, let record = selected, var profile = record.verifiedRoutes,
              let identity = record.identity else { return }
        do {
            try profile.validate(id: record.id, endpoint: record.endpoint, token: record.deviceSecret, session: identity)
            profile.enabled = enabled
            try update(record.id) { $0.verifiedRoutes = profile }
            routes.invalidate()
        } catch { self.error = PersonalRouteWorkspace.message(error) }
    }

    /// Switching only replaces local transports. Uncertain commands remain stored for receipt review.
    @discardableResult func recoverPersonalConnection() async -> Bool {
        guard active, foreground, !busy, !requiresMaintenance, !routes.editing,
              let record = selected, record.identity != nil, record.verifiedRoutes?.enabled == true else { return false }
        let operation = generation
        let verified = await routes.resolve(record: record, isCurrent: { [weak self] in
            self?.routeIsCurrent(record, operation: operation) == true
        }, activate: { [weak self] endpoint in
            guard let self, self.routeIsCurrent(record, operation: operation) else { throw HouseholdFailure.changedIdentity }
            try self.update(record.id) { $0.endpoint = endpoint }
            self.generation += 1
            self.clearVisible(preservingRoutes: true)
            self.configureOfflineLibrary()
        })
        if !verified, routeIsCurrent(record, operation: operation), !routes.busy, !Task.isCancelled {
            clearVisible(preservingRoutes: true)
            if routes.lastFailure == .authentication || routes.lastFailure == .changedIdentity {
                try? withdrawOfflineLibrary(record.id)
            } else { configureOfflineLibrary() }
            error = routes.message
        }
        return verified
    }

    /// A foreground network change can recover reads; it never invokes a saved mutation.
    func checkPersonalConnection() async {
        guard selected?.verifiedRoutes?.enabled == true else { return }
        let previous = selected?.endpoint
        if await recoverPersonalConnection(), selected?.endpoint != previous || session != routes.verifiedSession {
            await refresh()
        }
    }

    private func routeIsCurrent(_ record: HouseholdConnectionRecord, operation: Int) -> Bool {
        active && foreground && !busy && !requiresMaintenance && generation == operation
            && selected?.id == record.id && selected?.endpoint == record.endpoint
            && selected?.identity == record.identity && selected?.deviceSecret == record.deviceSecret
            && selected?.verifiedRoutes == record.verifiedRoutes && !Task.isCancelled
    }

    func sceneChanged(active: Bool) async {
        foreground = active
        if active { await refresh(); await personalHealth?.refreshOnActivation() }
        else {
            generation += 1; busy = false; routes.invalidate()
            personalHealth?.invalidate(); personalHealth = nil
            offlineLibrary?.invalidate(); offlineLibrary = nil
            maintenance?.background(); clearOrdinary(preservingQuiet: true)
        }
    }

    private func configureMaintenance(record: HouseholdConnectionRecord, session: HouseholdSession) {
        guard session.role == "owner", session.capabilities.arrangementMaintenance == true else {
            maintenance?.invalidate(); maintenance = nil; return
        }
        if let maintenance, maintenance.connection.id == record.id, maintenance.connection.session.identity == session.identity { return }
        maintenance?.invalidate(); clearOrdinary(preservingQuiet: true)
        let connection = record.connection(for: session)
        maintenance = ArrangementMaintenanceWorkspace(connection: connection, client: maintenanceClient(connection), reviews: arrangementClient(connection), permitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.foreground && self.state.selected == record.id && self.session?.identity == session.identity
        }, entered: { [weak self] in
            guard let self, self.active, self.state.selected == record.id, self.session?.identity == session.identity else { return }
            self.clearOrdinary()
        }, finished: { [weak self] in
            guard let self, self.active, self.state.selected == record.id, self.session?.identity == session.identity else { return }
            self.maintenance?.invalidate(); self.maintenance = nil
            self.clearOrdinary(); self.maintenanceChecking = true
            Task { await self.refresh() }
        }, revoked: { [weak self] in
            guard let self, self.active, self.state.selected == record.id, self.session?.identity == session.identity else { return }
            self.clearVisible()
            do { try self.forget(record.id); self.error = HouseholdFailure.authentication.localizedDescription }
            catch { self.error = HouseholdFailure.storage.localizedDescription }
        })
    }

    var controlRecoveries: [PersonalControlTombstone] {
        guard active, let session, selected?.identity?.identity == session.identity else { return [] }
        return (state.controlTombstones ?? []).filter { $0.matches(session) }
    }
    /// A new credential may read the same account's historical receipt, never recreate its POST.
    func reconcileControlRecovery(_ id: UUID) async {
        guard active, recoveryBusy == nil, let record = selected, let session,
              let tombstone = controlRecoveries.first(where: { $0.id == id }) else { return }
        let operation = generation; recoveryBusy = id; error = nil
        defer { if operation == generation { recoveryBusy = nil } }
        do {
            let connection = record.connection(for: session)
            let transport = personalClient(connection)
            let fresh = try await transport.session()
            try check(operation, record.id); try fresh.validate(); try tombstone.validate()
            guard fresh.identity == session.identity, fresh.context == session.context else { throw HouseholdFailure.changedIdentity }
            let receipt = try await transport.receipt(id)
            try check(operation, record.id); try tombstone.validate(receipt, session: fresh)
            guard self.session == session else { throw HouseholdFailure.changedIdentity }
            var next = state
            guard let index = next.controlTombstones?.firstIndex(where: { $0 == tombstone }) else { return }
            if receipt.uncertain { next.controlTombstones?[index].unresolvedState = receipt.state }
            else { next.controlTombstones?.remove(at: index) }
            try persist(next)
            notice = receipt.message
        } catch {
            guard operation == generation else { return }
            if error as? HouseholdFailure == .authentication { clearVisible(); try? forget(record.id) }
            else if error as? HouseholdFailure == .changedIdentity { clearVisible() }
            self.error = PersonalControlFailure.message(for: error)
        }
    }
    func canReviewControlRecovery(_ item: PersonalControlTombstone) -> Bool {
        recoveryBusy == nil && controlRecoveries.contains(item) && item.unresolvedState != "executing"
            && Date().timeIntervalSince1970 * 1_000 >= Double(item.expiresAt)
    }
    func reviewControlRecovery(_ id: UUID) {
        guard let item = controlRecoveries.first(where: { $0.id == id }), canReviewControlRecovery(item) else { return }
        do {
            var next = state; next.controlTombstones?.removeAll { $0 == item }; try persist(next)
            notice = "Reviewed after checking the bed. The earlier outcome remains unknown; no command was resent."
        } catch { self.error = HouseholdFailure.storage.localizedDescription }
    }
    func erasePersonalLocalData() {
        generation += 1; clearVisible()
        do {
            for record in state.connections { try withdrawOfflineLibrary(record.id) }
            for record in state.connections { try BedtimeRitualConnection.removePersonalData(record: record) }
            try PersonalHealthWorkspace.eraseAllLocalData(snapshots: healthSnapshots)
            let identities = try state.connections.compactMap { try $0.identity.map(PersonalHealthIdentity.init(session:)) }
            try PersonalReportWorkspace.eraseAllLocalData(identities: identities, snapshots: reportSnapshots)
            try persist(.init()); notice = "Personal credentials, saved readings, Health imports, reports, model keys, drafts and recovery records erased from this device."
        }
        catch { self.error = HouseholdFailure.storage.localizedDescription }
    }

    private func configureTemperature(record: HouseholdConnectionRecord, session: HouseholdSession, unit: TemperatureFormat) {
        guard session.capabilities.personalControls else { temperature?.invalidate(); temperature = nil; return }
        if let temperature, temperature.connection.id == record.id, temperature.connection.session == session {
            temperature.unit = unit; return
        }
        temperature?.invalidate()
        let operation = generation
        let connection = record.connection(for: session)
        temperature = PersonalTemperatureWorkspace(connection: connection, client: personalClient(connection), unit: unit,
            permitted: { [weak self] in
                guard let self else { return false }
                return self.active && self.generation == operation && self.state.selected == record.id && self.session == session
            }, load: { [weak self] in
                guard let self, self.active, self.state.selected == record.id, self.generation == operation,
                      let saved = self.state.connections.first(where: { $0.id == record.id }), saved.identity?.identity == session.identity else { throw HouseholdFailure.changedIdentity }
                return saved.personalControls ?? []
            }, save: { [weak self] attempt in
                guard let self, self.active, self.state.selected == record.id, self.generation == operation,
                      self.session?.context == session.context else { throw HouseholdFailure.changedIdentity }
                try self.saveControl(attempt, recordId: record.id, session: session)
            }, recoveryPending: { [weak self] in
                self?.controlRecoveries.isEmpty == false || self?.hasUnresolvedPublicationEffects == true
            }, revoked: { [weak self] in
                guard let self, self.generation == operation, self.state.selected == record.id else { return }
                self.clearVisible()
                do { try self.forget(record.id); self.error = HouseholdFailure.authentication.localizedDescription }
                catch { self.error = HouseholdFailure.storage.localizedDescription }
            }, stopping: { [weak self] in
                guard let self, self.generation == operation, self.state.selected == record.id else { return }
                self.publication?.stopUnsentPublication()
            })
    }

    /// All child writes merge into the parent's latest vault state, preserving drafts and other accounts.
    private func saveControl(_ attempt: PersonalControlAttempt, recordId: UUID, session: HouseholdSession) throws {
        try attempt.validate()
        guard attempt.request.scope.belongs(to: session) else { throw HouseholdFailure.changedIdentity }
        try update(recordId) { saved in
            var attempts = saved.personalControls ?? []
            if let index = attempts.firstIndex(where: { $0.id == attempt.id }) {
                let previous = attempts[index]
                guard previous.request == attempt.request, previous.body == attempt.body,
                      previous.authorizedZones == attempt.authorizedZones,
                      previous.receipt?.finishedAt == nil || previous.receipt == attempt.receipt else { throw HouseholdFailure.invalid }
                attempts[index] = attempt
            } else {
                guard attempt.request.scope.matches(session) else { throw HouseholdFailure.changedIdentity }
                // Reserve recovery space before POST; never evict an executing or uncertain request.
                guard unresolvedRequestCount < PersonalControlTombstone.capacity else { throw PersonalControlFailure.recoveryCapacity }
                attempts.append(attempt)
            }
            // Keep every unresolved request; retain the newest completed/reviewed receipts for context.
            let retained = Set(attempts.filter { !$0.needsReview }.suffix(30).map(\.id))
            saved.personalControls = attempts.filter { $0.needsReview || retained.contains($0.id) }
        }
    }

    private var unresolvedRequestCount: Int {
        let savedRequests = state.connections.reduce(0) { count, connection in
            let controls = (connection.personalControls ?? []).filter(\.needsReview).count
            let publications = (connection.personalPublications ?? []).filter(\.unresolved).count
            return count + controls + publications
        }
        let controlMarkers = state.controlTombstones?.count ?? 0
        let publicationMarkers = state.publicationTombstones?.count ?? 0
        return savedRequests + controlMarkers + publicationMarkers
    }
    var hasUnresolvedPublicationEffects: Bool {
        active && session != nil && ((selected?.personalPublications ?? []).contains(where: \.unresolved) || !publicationRecoveries.isEmpty)
    }
    private var hasUnresolvedControlEffects: Bool {
        active && session != nil && ((selected?.personalControls ?? []).contains(where: \.needsReview) || !controlRecoveries.isEmpty)
    }
    var publicationRecoveries: [PersonalRoutineTombstone] {
        guard active, let session, selected?.identity?.identity == session.identity else { return [] }
        return (state.publicationTombstones ?? []).filter { $0.matches(session) }
    }
    func reconcilePublicationRecovery(_ id: UUID) async {
        guard active, recoveryBusy == nil, let record = selected, let session,
              let marker = publicationRecoveries.first(where: { $0.id == id }) else { return }
        let operation = generation; recoveryBusy = id; error = nil
        defer { if operation == generation { recoveryBusy = nil } }
        do {
            let connection = record.connection(for: session)
            let transport = routineClient(connection)
            let fresh = try await transport.session()
            try check(operation, record.id); try fresh.validate(); try marker.validate()
            guard fresh.context == session.context else { throw HouseholdFailure.changedIdentity }
            let receipt = try await transport.publication(id)
            try check(operation, record.id); try marker.validate(receipt, session: fresh)
            guard self.session == session else { throw HouseholdFailure.changedIdentity }
            var next = state
            guard let index = next.publicationTombstones?.firstIndex(where: { $0 == marker }) else { return }
            if receipt.unresolved { next.publicationTombstones?[index].unresolvedState = receipt.scheduler }
            else { next.publicationTombstones?.remove(at: index) }
            try persist(next); notice = receipt.message
        } catch {
            guard operation == generation else { return }
            if error as? HouseholdFailure == .authentication { clearVisible(); try? forget(record.id) }
            else if error as? HouseholdFailure == .changedIdentity { clearVisible() }
            self.error = PersonalRoutineFailure.message(for: error)
        }
    }
    private func configurePublication(record: HouseholdConnectionRecord, session: HouseholdSession) {
        if let publication, publication.connection.id == record.id, publication.connection.session == session { return }
        publication?.invalidate()
        let operation = generation
        let connection = record.connection(for: session)
        publication = PersonalRoutineWorkspace(connection: connection, client: routineClient(connection), permitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.generation == operation && self.state.selected == record.id && self.session == session
        }, ready: { [weak self] in self?.maySave == true }, savedDraft: { [weak self] in self?.routines }, load: { [weak self] in
            guard let self, self.active, self.state.selected == record.id, self.generation == operation,
                  let saved = self.state.connections.first(where: { $0.id == record.id }), saved.identity?.identity == session.identity else { throw HouseholdFailure.changedIdentity }
            return saved.personalPublications ?? []
        }, save: { [weak self] attempt in
            guard let self, self.active, self.state.selected == record.id, self.generation == operation,
                  self.session?.context == session.context else { throw HouseholdFailure.changedIdentity }
            try self.savePublication(attempt, recordId: record.id, session: session)
        }, recoveryPending: { [weak self] in
            self?.publicationRecoveries.isEmpty == false || self?.hasUnresolvedControlEffects == true
        }, revoked: { [weak self] in
            guard let self, self.generation == operation, self.state.selected == record.id else { return }
            self.clearVisible()
            do { try self.forget(record.id); self.error = HouseholdFailure.authentication.localizedDescription }
            catch { self.error = HouseholdFailure.storage.localizedDescription }
        }, cacheReview: { [weak self] review in
            guard let self, self.generation == operation, self.session == session, self.state.selected == record.id else { return }
            self.offlineLibrary?.save(review, temperatureUnit: self.preferences?.preferences.displayUnit ?? "F")
        }, withdrawCache: { [weak self] in
            guard let self, self.generation == operation, self.state.selected == record.id else { return }
            try? self.withdrawOfflineLibrary(record.id)
        })
    }
    private func configureArrangement(record: HouseholdConnectionRecord, session: HouseholdSession) {
        if let arrangement, !arrangement.isInvalidated, arrangement.connection.id == record.id, arrangement.connection.session == session { return }
        arrangement?.invalidate()
        let operation = generation
        let connection = record.connection(for: session)
        arrangement = ArrangementReviewWorkspace(connection: connection, client: arrangementClient(connection), permitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.generation == operation && self.state.selected == record.id && self.session == session
        }, ready: { [weak self] in self?.maySave == true }, revoked: { [weak self] in
            guard let self, self.generation == operation, self.state.selected == record.id else { return }
            self.clearVisible()
            do { try self.forget(record.id); self.error = HouseholdFailure.authentication.localizedDescription }
            catch { self.error = HouseholdFailure.storage.localizedDescription }
        })
    }
    /// Offline reads use the last validated identity only; they never create an active session.
    private func configureOfflineLibrary() {
        configurePersonalHealth()
        configurePersonalReports()
        guard active, foreground, let record = selected, record.offlineBlocked != true, let identity = record.identity else { return }
        if let offlineLibrary, !offlineLibrary.invalidated, offlineLibrary.connection.id == record.id,
           offlineLibrary.connection.session == identity, offlineLibrary.connection.token == record.deviceSecret { return }
        offlineLibrary?.invalidate()
        let connection = record.connection(for: identity)
        let operation = generation
        offlineLibrary = PersonalOfflineLibraryWorkspace(connection: connection, store: offlineStore, permitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.foreground && self.generation == operation && self.state.selected == record.id
                && self.selected?.identity == identity && self.selected?.offlineBlocked != true && self.selected?.deviceSecret == record.deviceSecret
        })
        offlineLibrary?.restore()
    }
    /// Persist denial before removing ciphertext, so a failed removal cannot re-expose a revoked copy.
    private func withdrawOfflineLibrary(_ identifier: UUID) throws {
        if personalReports?.access.connectionID == identifier { personalReports?.invalidate(); personalReports = nil }
        if personalHealth?.access.connectionID == identifier { personalHealth?.invalidate(); personalHealth = nil }
        if offlineLibrary?.connection.id == identifier { offlineLibrary?.invalidate(); offlineLibrary = nil }
        guard let record = state.connections.first(where: { $0.id == identifier }) else { return }
        try update(identifier) { $0.offlineBlocked = true }
        if let identity = record.identity {
            try offlineStore.remove(connection: record.connection(for: identity))
        }
    }

    /// Cached reads use a retained identity; new imports also require the current live account session.
    private func configurePersonalHealth() {
        guard active, foreground, let record = selected, let identity = record.identity,
              let access = try? PersonalHealthAccess(record: record, session: identity) else {
            personalHealth?.invalidate(); personalHealth = nil; return
        }
        if let personalHealth, !personalHealth.isInvalidated, personalHealth.access == access { return }
        personalHealth?.invalidate()
        let operation = generation
        personalHealth = PersonalHealthWorkspace(access: access, displayName: identity.person.displayName, currentAccess: { [weak self] in
            guard let self, self.active, self.foreground, self.generation == operation,
                  let current = self.selected, current.id == record.id, let session = current.identity else { return nil }
            return try? PersonalHealthAccess(record: current, session: session)
        }, importPermitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.foreground && !self.busy && !self.requiresMaintenance
                && self.generation == operation && self.session == identity && self.selected?.id == record.id
        }, snapshots: healthSnapshots)
        personalHealth?.restore()
    }

    /// Reports retain personal ownership while fresh creation requires the current live grant.
    private func configurePersonalReports() {
        guard active, foreground, let record = selected, let identity = record.identity,
              identity.capabilities.personalDeviceReports == true, let health = personalHealth else {
            personalReports?.invalidate(); personalReports = nil; return
        }
        if let personalReports, !personalReports.isInvalidated, personalReports.access == health.access { return }
        personalReports?.invalidate()
        let operation = generation
        personalReports = PersonalReportWorkspace(health: health, currentAccess: { [weak self] in
            guard let self, self.active, self.foreground, self.generation == operation,
                  let current = self.selected, current.id == record.id, let retained = current.identity,
                  retained.capabilities.personalDeviceReports == true else { return nil }
            return try? PersonalHealthAccess(record: current, session: retained)
        }, requestPermitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.foreground && !self.busy && !self.requiresMaintenance
                && self.generation == operation && self.session == identity && self.selected?.id == record.id
        }, snapshots: reportSnapshots)
        personalReports?.restore()
    }

    private func configureHistory(record: HouseholdConnectionRecord, session: HouseholdSession) {
        if let history, !history.isInvalidated, history.connection.id == record.id, history.connection.session == session { return }
        history?.invalidate()
        let operation = generation
        let connection = record.connection(for: session)
        history = PersonalHistoryWorkspace(connection: connection, client: historyClient(connection), permitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.generation == operation && self.state.selected == record.id && self.session == session
        }, revoked: { [weak self] in
            guard let self, self.generation == operation, self.state.selected == record.id else { return }
            self.clearVisible()
            do { try self.forget(record.id); self.error = HouseholdFailure.authentication.localizedDescription }
            catch { self.error = HouseholdFailure.storage.localizedDescription }
        }, cachePage: { [weak self] page, appending in
            guard let self, self.generation == operation, self.session == session, self.state.selected == record.id else { return }
            self.offlineLibrary?.save(page, appending: appending)
        }, withdrawCache: { [weak self] in
            guard let self, self.generation == operation, self.state.selected == record.id else { return }
            try? self.withdrawOfflineLibrary(record.id)
        })
    }
    private func configureLearning(record: HouseholdConnectionRecord, session: HouseholdSession) {
        if let learning, !learning.isInvalidated, learning.connection.id == record.id, learning.connection.session == session { return }
        learning?.invalidate()
        let operation = generation
        let connection = record.connection(for: session)
        learning = PersonalLearningWorkspace(connection: connection, client: learningClient(connection), permitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.foreground && self.generation == operation && self.state.selected == record.id && self.session == session && !self.requiresMaintenance
        }, revoked: { [weak self] in
            guard let self, self.generation == operation, self.state.selected == record.id else { return }
            self.clearVisible()
            do { try self.forget(record.id); self.error = HouseholdFailure.authentication.localizedDescription }
            catch { self.error = HouseholdFailure.storage.localizedDescription }
        })
    }
    private func configureExperiments(record: HouseholdConnectionRecord, session: HouseholdSession) {
        if let existing = experimentConnection, let experiments, !experiments.invalidated,
           existing.id == record.id, existing.endpoint == record.endpoint, existing.token == record.deviceSecret, existing.session == session { return }
        experiments?.invalidate(); experiments = nil; experimentConnection = nil
        guard session.capabilities.comfortExperiments == true else { return }
        let connection = record.connection(for: session)
        experimentConnection = connection
        experiments = ComfortExperimentWorkspace(client: experimentClient(connection), permitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.foreground && self.state.selected == record.id && self.session == session
                && self.selected?.deviceSecret == record.deviceSecret && self.selected?.endpoint == record.endpoint && !self.requiresMaintenance
        }, revoked: { [weak self] in
            guard let self, self.active, self.state.selected == record.id, self.session == session else { return }
            self.clearVisible()
            do { try self.forget(record.id); self.error = HouseholdFailure.authentication.localizedDescription }
            catch { self.error = HouseholdFailure.storage.localizedDescription }
        }, now: experimentNow)
    }
    private func configureJournal(record: HouseholdConnectionRecord, session: HouseholdSession) {
        if let journal, !journal.isInvalidated, journal.connection.id == record.id, journal.connection.session == session { return }
        journal?.invalidate()
        let operation = generation
        let connection = record.connection(for: session)
        journal = PersonalJournalWorkspace(connection: connection, client: journalClient(connection), permitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.foreground && self.generation == operation && self.state.selected == record.id && self.session == session && !self.requiresMaintenance
        }, revoked: { [weak self] in
            guard let self, self.generation == operation, self.state.selected == record.id else { return }
            self.clearVisible()
            do { try self.forget(record.id); self.error = HouseholdFailure.authentication.localizedDescription }
            catch { self.error = HouseholdFailure.storage.localizedDescription }
        })
    }
    /// Retain an uncertain quiet receipt across suspension, but never across a credential or account change.
    private func configureQuiet(record: HouseholdConnectionRecord, session: HouseholdSession) {
        if let quiet, !quiet.isInvalidated, quiet.connection.id == record.id, quiet.connection.endpoint == record.endpoint,
           quiet.connection.token == record.deviceSecret, quiet.connection.session == session { return }
        quiet?.invalidate()
        let connection = record.connection(for: session)
        quiet = PersonalQuietWorkspace(connection: connection, client: quietClient(connection), permitted: { [weak self] in
            guard let self else { return false }
            return self.active && self.foreground && self.state.selected == record.id && self.session == session
                && self.selected?.deviceSecret == record.deviceSecret && self.selected?.endpoint == record.endpoint && !self.requiresMaintenance
        }, revoked: { [weak self] in
            guard let self, self.active, self.state.selected == record.id, self.session == session else { return }
            self.clearVisible()
            do { try self.forget(record.id); self.error = HouseholdFailure.authentication.localizedDescription }
            catch { self.error = HouseholdFailure.storage.localizedDescription }
        })
    }
    /// Merge publication results into the latest parent vault without dropping drafts or controls.
    private func savePublication(_ attempt: PersonalRoutineAttempt, recordId: UUID, session: HouseholdSession) throws {
        try attempt.validate()
        guard attempt.request.scope.belongs(to: session) else { throw HouseholdFailure.changedIdentity }
        try update(recordId) { saved in
            var attempts = saved.personalPublications ?? []
            if let index = attempts.firstIndex(where: { $0.id == attempt.id }) {
                let previous = attempts[index]
                guard previous.request == attempt.request, previous.body == attempt.body, previous.review == attempt.review else { throw HouseholdFailure.invalid }
                if let receipt = previous.receipt {
                    guard let replacement = attempt.receipt, replacement.mayReplace(receipt) else { throw HouseholdFailure.invalid }
                }
                attempts[index] = attempt
            } else {
                guard attempt.request.scope.matches(session) else { throw HouseholdFailure.changedIdentity }
                guard unresolvedRequestCount < PersonalControlTombstone.capacity else { throw PersonalControlFailure.recoveryCapacity }
                attempts.append(attempt)
            }
            let retained = Set(attempts.filter { !$0.unresolved }.suffix(30).map(\.id))
            saved.personalPublications = attempts.filter { $0.unresolved || retained.contains($0.id) }
        }
    }
}

extension HouseholdWorkspace {
    /// Sharing always revalidates the personal session and never borrows the household owner key.
    func connectPersonalReportSharing() async throws -> MorningReportConnection {
        guard active, foreground, !busy, !requiresMaintenance, pending == nil,
              let record = selected, record.offlineBlocked != true, let session,
              record.identity == session, session.capabilities.personalReports == true,
              session.capabilities.personalDeviceReports == true, personalReports?.available == true else {
            throw MorningReportSharingFailure.unavailable
        }
        let operation = generation
        do {
            let fresh: HouseholdSession = try await read("household/session", record: record)
            try check(operation, record.id)
            try fresh.validate()
            guard fresh == session, self.session == session, selected?.identity == session,
                  selected?.endpoint == record.endpoint, selected?.deviceSecret == record.deviceSecret,
                  selected?.offlineBlocked != true, !requiresMaintenance, !busy, pending == nil,
                  personalReports?.available == true else { throw HouseholdFailure.changedIdentity }
            let identity = try PersonalHealthIdentity(session: fresh)
            let scope = MorningReportScope.personal(podID: identity.podID, householdID: identity.householdID,
                accountID: identity.accountID, sleeperID: identity.sleeperID, sessionRevision: fresh.sessionRevision,
                householdRevision: fresh.householdRevision, assignmentRevision: fresh.assignmentRevision)
            let transport = try reportClient(record.endpoint, record.deviceSecret, scope)
            return MorningReportConnection(address: record.endpoint.absoluteString, transport: transport, isCurrent: { [weak self] in
                guard let self else { return false }
                return self.active && self.foreground && self.generation == operation && !self.busy
                    && !self.requiresMaintenance && self.pending == nil && self.selected?.id == record.id
                    && self.selected?.endpoint == record.endpoint && self.selected?.deviceSecret == record.deviceSecret
                    && self.selected?.offlineBlocked != true && self.selected?.identity == session && self.session == session
                    && self.personalReports?.available == true
            }, authorizationFailed: { [weak self] failure in
                guard let self, self.active, self.foreground, self.generation == operation, self.selected?.id == record.id else { return }
                self.clearVisible()
                if failure == .authentication { try? self.forget(record.id) }
                else { try? self.withdrawOfflineLibrary(record.id) }
            })
        } catch {
            guard active, foreground, operation == generation, selected?.id == record.id else {
                throw MorningReportSharingFailure.changedAccount
            }
            if error as? HouseholdFailure == .authentication {
                clearVisible(); try? forget(record.id)
                throw MorningReportSharingFailure.authentication
            }
            if [.changedIdentity, .forbidden, .invalid].contains(error as? HouseholdFailure) {
                clearVisible(); try? withdrawOfflineLibrary(record.id)
                throw MorningReportSharingFailure.changedAccount
            }
            throw error as? MorningReportSharingFailure ?? MorningReportSharingFailure.uncertain
        }
    }

    /// A live Watch request may wake the phone in the background. It refreshes only this account's bed controls.
    var remoteContext: [String] {
        [String(active), String(generation), selected?.id.uuidString ?? "", String(requiresMaintenance)]
    }

    /// Unlike sensor work, an audio callback must survive a normal trip to Shortcuts.
    var bedtimeAudioContext: [String] {
        [String(active), selected?.id.uuidString ?? ""] + (selected?.identity?.identity ?? [])
    }
    func bedtimeAudioSession() throws -> BedtimeRitualSession {
        guard active, foreground, !requiresMaintenance, let record = selected,
              let session, record.identity == session, record.offlineBlocked != true else { throw BedtimeRitualFailure.connectionRequired }
        guard session.capabilities.householdQuiet == true else { throw BedtimeRitualFailure.quietUnavailable }
        let connection = record.connection(for: session)
        return try BedtimeRitualConnection.personal(connection) { [weak self] in
            guard let self else { return false }
            return self.active && self.selected?.id == record.id && self.selected?.identity == session
                && self.selected?.deviceSecret == record.deviceSecret && self.selected?.endpoint == record.endpoint
                && self.selected?.offlineBlocked != true
        }
    }
    /// Resolve protected storage before the remote captures its account boundary.
    func prepareRemoteAccess() throws {
        guard active, !busy else { throw BedRemoteFailure.unavailable }
        try loadStorageIfNeeded()
    }
    func prepareRemoteTemperature() async throws -> (HouseholdSession, PersonalTemperatureWorkspace) {
        try prepareRemoteAccess()
        guard pending == nil, maintenance?.entered != true,
              let record = selected, record.offlineBlocked != true else { throw BedRemoteFailure.unavailable }
        let operation = generation
        let value: HouseholdSession = try await read("household/session", record: record)
        try value.validate()
        guard active, generation == operation, selected?.id == record.id, !Task.isCancelled,
              let identity = record.identity, identity.identity == value.identity,
              value.capabilities.personalControls else { throw HouseholdFailure.changedIdentity }
        if identity != value { try withdrawOfflineLibrary(record.id) }
        if session != value { clearOrdinary() }
        session = value
        try update(record.id) { $0.identity = value }
        configureTemperature(record: record, session: value, unit: .fahrenheit)
        guard let temperature else { throw BedRemoteFailure.unavailable }
        await temperature.refresh()
        guard active, generation == operation, selected?.id == record.id, session == value,
              temperature.bed?.availability == "ready" else { throw BedRemoteFailure.unavailable }
        return (value, temperature)
    }
    func readRemoteWake(for bed: PersonalBed) async throws -> PersonalNextWake {
        guard active, let record = selected, let session, bed.scope.matches(session) else { throw HouseholdFailure.changedIdentity }
        let expected = remoteContext
        let value: PersonalNextWake = try await read("me/alarm/next", record: record)
        guard active, expected == remoteContext, self.session == session else { throw HouseholdFailure.changedIdentity }
        try value.validate(for: bed, now: .now)
        return value
    }
}
