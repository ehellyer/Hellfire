//
//  TransferStoreTests.swift
//  HellfireTests
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import Testing
@testable import Hellfire

@Suite("HellfireStorage")
struct HellfireStorageTests {

    @Test("Defect 5: support data uses Application Support where persistent storage exists (never Documents)")
    func supportDirectoryPersistent() {
        let url = HellfireStorage.baseDirectory(for: .support, persistentStorageAvailable: true)
        #expect(url == URL.applicationSupportDirectory)
        #expect(url != URL.documentsDirectory)
    }

    @Test("tvOS rule: without persistent storage, support data falls back to Caches")
    func supportDirectoryWithoutPersistentStorage() {
        #expect(HellfireStorage.baseDirectory(for: .support, persistentStorageAvailable: false) == URL.cachesDirectory)
    }

    @Test("Purgeable data always uses Caches", arguments: [true, false])
    func cachesDirectory(persistent: Bool) {
        #expect(HellfireStorage.baseDirectory(for: .caches, persistentStorageAvailable: persistent) == URL.cachesDirectory)
    }

    @Test("The current platform reports the expected persistent storage capability")
    func platformCapability() {
#if os(tvOS)
        #expect(HellfireStorage.supportsPersistentStorage == false)
#else
        #expect(HellfireStorage.supportsPersistentStorage)
#endif
    }

    @Test("directory(for:) creates Hellfire/<app>/<components> beneath an injected root")
    func injectedRoot() throws {
        let root = try makeTemporaryDirectory()
        let url = try HellfireStorage.directory(for: .support, root: root, components: ["Transfers", "x"])
        #expect(url == root.appending(components: "Hellfire", HellfireStorage.appIdentifier, "Transfers", "x"))
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }
}

@Suite("SQLiteManager")
struct SQLiteManagerTests {

    @Test("Defect 5: opening an invalid path throws instead of crashing")
    func invalidPathThrows() throws {
        let root = try makeTemporaryDirectory()
        // A directory cannot be opened as a database file.
        #expect(throws: SQLiteError.self) {
            _ = try SQLiteManager(databaseURL: root)
        }
        #expect(throws: SQLiteError.self) {
            _ = try SQLiteManager(databaseURL: root.appending(components: "missing", "folder", "db.sqlite"))
        }
    }

    @Test("Opens in WAL mode and supports transactions with rollback")
    func walAndTransactions() throws {
        let db = try SQLiteManager(databaseURL: try makeTemporaryDirectory().appending(component: "t.sqlite"))
        let mode = try db.query("PRAGMA journal_mode;") { $0.string(at: 0) }.first
        #expect(mode == "wal")

        try db.execute("CREATE TABLE T (V INTEGER);")
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try db.transaction {
                try db.execute("INSERT INTO T (V) VALUES (:v);", bindings: ["v": 1])
                throw Boom()
            }
        }
        #expect(try db.query("SELECT COUNT(*) FROM T;") { $0.int64(at: 0) }.first == 0)
    }

    @Test("Binding an unknown parameter throws")
    func unknownParameter() throws {
        let db = try SQLiteManager(databaseURL: try makeTemporaryDirectory().appending(component: "t.sqlite"))
        try db.execute("CREATE TABLE T (V INTEGER);")
        #expect(throws: SQLiteError.self) {
            try db.execute("INSERT INTO T (V) VALUES (:v);", bindings: ["nope": 1])
        }
    }
}

@Suite("TransferStore")
struct TransferStoreTests {

    private func makeRecord(_ id: TransferID = UUID(), session: String = "s", state: TransferState = .running) -> TransferRecord {
        TransferRecord(id: id,
                       sessionIdentifier: session,
                       taskIdentifier: 42,
                       kind: .upload,
                       state: state,
                       url: URL(string: "https://example.com/upload"),
                       bodyFileURL: URL(filePath: "/tmp/body file.bin"),
                       ownsBodyFile: true,
                       destinationURL: nil,
                       resumeDataURL: nil,
                       createdDate: Date(timeIntervalSince1970: 1_000),
                       updatedDate: Date(timeIntervalSince1970: 1_000))
    }

    private func makeStore() throws -> (TransferStore, URL) {
        let url = try makeTemporaryDirectory().appending(component: "Transfers.sqlite")
        return (try TransferStore(databaseURL: url), url)
    }

    @Test("Save, fetch, update and delete round-trip every field")
    func crud() async throws {
        let (store, _) = try makeStore()
        var record = makeRecord()

        try await store.save(record)
        let fetched = try #require(try await store.fetch(record.id))
        #expect(fetched.id == record.id)
        #expect(fetched.taskIdentifier == 42)
        #expect(fetched.kind == .upload)
        #expect(fetched.state == .running)
        #expect(fetched.url == record.url)
        #expect(fetched.bodyFileURL == record.bodyFileURL)
        #expect(fetched.ownsBodyFile)
        #expect(fetched.destinationURL == nil)
        #expect(fetched.createdDate == record.createdDate)

        record.state = .paused
        record.taskIdentifier = nil
        try await store.save(record)
        let updated = try #require(try await store.fetch(record.id))
        #expect(updated.state == .paused)
        #expect(updated.taskIdentifier == nil)

        try await store.delete(record.id)
        #expect(try await store.fetch(record.id) == nil)
    }

    @Test("Missing records fetch as nil and delete without error")
    func missing() async throws {
        let (store, _) = try makeStore()
        #expect(try await store.fetch(UUID()) == nil)
        try await store.delete(UUID())
    }

    @Test("fetchAll filters by session, oldest first")
    func fetchAll() async throws {
        let (store, _) = try makeStore()
        var older = makeRecord(session: "a")
        older.createdDate = Date(timeIntervalSince1970: 1)
        var newer = makeRecord(session: "a")
        newer.createdDate = Date(timeIntervalSince1970: 2)
        try await store.save(newer)
        try await store.save(older)
        try await store.save(makeRecord(session: "b"))

        let records = try await store.fetchAll(sessionIdentifier: "a")
        #expect(records.map(\.id) == [older.id, newer.id])
    }

    @Test("Defect 5: 200 concurrent operations through the actor all succeed")
    func concurrentAccess() async throws {
        let (store, _) = try makeStore()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<200 {
                group.addTask {
                    let record = makeRecord()
                    try await store.save(record)
                    #expect(try await store.fetch(record.id) != nil)
                    try await store.delete(record.id)
                }
            }
            try await group.waitForAll()
        }
        #expect(try await store.fetchAll(sessionIdentifier: "s").isEmpty)
    }

    @Test("A purged database file (tvOS caches purge) is recreated empty")
    func purgedDatabaseIsRecreated() async throws {
        let (store, url) = try makeStore()
        try await store.save(makeRecord())

        try FileManager.default.removeItem(at: url.deletingLastPathComponent())

        #expect(try await store.fetchAll(sessionIdentifier: "s").isEmpty)
        try await store.save(makeRecord())
        #expect(try await store.fetchAll(sessionIdentifier: "s").count == 1)
    }

    @Test("Defect 10: corrupt rows throw instead of crashing")
    func corruptRow() async throws {
        let (store, url) = try makeStore()
        let raw = try SQLiteManager(databaseURL: url)
        try raw.execute("""
            INSERT INTO Transfer (TransferID, SessionIdentifier, Kind, State, OwnsBodyFile, CreatedDate, UpdatedDate)
            VALUES ('not-a-uuid', 's', 'upload', 'running', 0, 0, 0);
            """)
        raw.close()

        await #expect(throws: SQLiteError.self) {
            _ = try await store.fetchAll(sessionIdentifier: "s")
        }
    }

    @Test("Migrates a Hellfire 4.x RequestItem table and adopts the legacy file")
    func legacyMigration() async throws {
        let directory = try makeTemporaryDirectory()
        let legacyURL = directory.appending(component: "HellfireMetaData.sqlite")
        let legacyID = UUID()
        let legacy = try SQLiteManager(databaseURL: legacyURL)
        try legacy.execute("""
            CREATE TABLE RequestItem (RequestIdentifier TEXT PRIMARY KEY, TaskIdentifier INTEGER NOT NULL, StreamBodyURL TEXT, RequestDate REAL);
            """)
        try legacy.execute("INSERT INTO RequestItem VALUES (:id, 7, :body, 1234);",
                           bindings: ["id": legacyID.uuidString, "body": "file:///tmp/legacy.txt"])
        legacy.close()

        let newURL = directory.appending(components: "new", "Transfers.sqlite")
        let store = try TransferStore(databaseURL: newURL, legacyDatabaseURL: legacyURL)

        #expect(FileManager.default.fileExists(atPath: legacyURL.path(percentEncoded: false)) == false)
        let records = try await store.fetchAll(sessionIdentifier: TransferStore.legacySessionIdentifier)
        let record = try #require(records.first)
        #expect(record.id == legacyID)
        #expect(record.taskIdentifier == 7)
        #expect(record.kind == .upload)
        #expect(record.ownsBodyFile)
        #expect(record.bodyFileURL == URL(string: "file:///tmp/legacy.txt"))

        let reopened = try SQLiteManager(databaseURL: newURL)
        #expect(try reopened.userVersion() == TransferStore.schemaVersion)
        #expect(try reopened.tableExists("RequestItem") == false)
    }
}
