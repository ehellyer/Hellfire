//
//  TransferStore.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation

/// The persisted bookkeeping for one transfer.
internal struct TransferRecord: Sendable, Equatable {
    var id: TransferID
    var sessionIdentifier: String
    var taskIdentifier: Int?
    var kind: TransferKind
    var state: TransferState
    var url: URL?
    var bodyFileURL: URL?
    var ownsBodyFile: Bool
    var destinationURL: URL?
    var resumeDataURL: URL?
    var createdDate: Date
    var updatedDate: Date
}

/// Persists transfer records in SQLite so background transfers can be reconnected after the app is relaunched.
///
/// The actor serializes all access to the underlying `SQLiteManager`.  If the database file disappears (tvOS may purge the
/// caches directory while the app is not running), it is transparently recreated empty.
internal actor TransferStore {

    /// The current schema version stored in `PRAGMA user_version`.
    static let schemaVersion = 1

    /// The background session identifier used by Hellfire 4.x, whose `RequestItem` rows are migrated.
    static let legacySessionIdentifier = "Hellfire.BackgroundUrlSession"

    /// Opens (creating and migrating if needed) the store.
    /// - Parameters:
    ///   - databaseURL: Location of the database file.  The parent directory is created if missing.
    ///   - legacyDatabaseURL: A Hellfire 4.x `HellfireMetaData.sqlite` to adopt if `databaseURL` does not exist yet.
    init(databaseURL: URL, legacyDatabaseURL: URL? = nil) throws {
        self.databaseURL = databaseURL
        if let legacyDatabaseURL {
            Self.adoptLegacyDatabase(at: legacyDatabaseURL, to: databaseURL)
        }
        self.database = try Self.open(databaseURL)
    }

    //MARK: - Private API

    private let databaseURL: URL
    private var database: SQLiteManager

    private static let table = "Transfer"
    private static let columns = "TransferID, SessionIdentifier, TaskIdentifier, Kind, State, URL, BodyFileURL, OwnsBodyFile, DestinationURL, ResumeDataURL, CreatedDate, UpdatedDate"

    /// Moves a 4.x database (and its WAL side files) into place if no new database exists yet.
    private static func adoptLegacyDatabase(at legacyURL: URL, to databaseURL: URL) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: legacyURL.path(percentEncoded: false)),
              fileManager.fileExists(atPath: databaseURL.path(percentEncoded: false)) == false else {
            return
        }
        try? fileManager.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(filePath: legacyURL.path(percentEncoded: false) + suffix)
            let destination = URL(filePath: databaseURL.path(percentEncoded: false) + suffix)
            if fileManager.fileExists(atPath: source.path(percentEncoded: false)) {
                try? fileManager.moveItem(at: source, to: destination)
            }
        }
    }

    private static func open(_ databaseURL: URL) throws -> SQLiteManager {
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteManager(databaseURL: databaseURL)
        try migrate(database)
        return database
    }

    /// Upgrades the schema to `schemaVersion`.
    static func migrate(_ database: SQLiteManager) throws {
        let version = try database.userVersion()
        guard version < schemaVersion else { return }

        try database.transaction {
            if version < 1 {
                try database.execute("""
                    CREATE TABLE IF NOT EXISTS \(table) (
                        TransferID TEXT PRIMARY KEY NOT NULL,
                        SessionIdentifier TEXT NOT NULL,
                        TaskIdentifier INTEGER,
                        Kind TEXT NOT NULL,
                        State TEXT NOT NULL,
                        URL TEXT,
                        BodyFileURL TEXT,
                        OwnsBodyFile INTEGER NOT NULL DEFAULT 0,
                        DestinationURL TEXT,
                        ResumeDataURL TEXT,
                        CreatedDate REAL NOT NULL,
                        UpdatedDate REAL NOT NULL
                    );
                    """)
                try database.execute("CREATE INDEX IF NOT EXISTS Transfer_Session ON \(table)(SessionIdentifier);")

                // Hellfire 4.x tracked multipart upload bodies in `RequestItem`.  Carry them over as running uploads so the
                // body files are cleaned up when the system reports their completion.
                if try database.tableExists("RequestItem") {
                    try database.execute("""
                        INSERT OR IGNORE INTO \(table) (\(columns))
                        SELECT RequestIdentifier, :session, TaskIdentifier, 'upload', 'running', NULL, StreamBodyURL, 1, NULL, NULL,
                               COALESCE(RequestDate, 0), COALESCE(RequestDate, 0)
                        FROM RequestItem;
                        """, bindings: ["session": legacySessionIdentifier])
                    try database.execute("DROP TABLE RequestItem;")
                }
            }
            try database.setUserVersion(schemaVersion)
        }
    }

    /// Returns the open database, recreating it if the file was purged.
    private func db() throws -> SQLiteManager {
        if FileManager.default.fileExists(atPath: databaseURL.path(percentEncoded: false)) == false {
            database.close()
            database = try Self.open(databaseURL)
        }
        return database
    }

    private static func url(_ string: String?) -> URL? {
        guard let string, string.isEmpty == false else { return nil }
        return URL(string: string)
    }

    private static func record(from row: SQLiteRow) throws -> TransferRecord {
        guard let idString = row.string(at: 0), let id = UUID(uuidString: idString) else {
            throw SQLiteError.corruptRow(message: "Invalid TransferID '\(row.string(at: 0) ?? "NULL")'.")
        }
        guard let session = row.string(at: 1),
              let kind = row.string(at: 3).flatMap(TransferKind.init(rawValue:)),
              let state = row.string(at: 4).flatMap(TransferState.init(rawValue:)) else {
            throw SQLiteError.corruptRow(message: "Invalid session, kind or state for transfer \(idString).")
        }
        return TransferRecord(id: id,
                              sessionIdentifier: session,
                              taskIdentifier: row.isNull(at: 2) ? nil : Int(row.int64(at: 2)),
                              kind: kind,
                              state: state,
                              url: url(row.string(at: 5)),
                              bodyFileURL: url(row.string(at: 6)),
                              ownsBodyFile: row.int64(at: 7) != 0,
                              destinationURL: url(row.string(at: 8)),
                              resumeDataURL: url(row.string(at: 9)),
                              createdDate: Date(timeIntervalSince1970: row.double(at: 10)),
                              updatedDate: Date(timeIntervalSince1970: row.double(at: 11)))
    }

    //MARK: - Internal API

    /// Inserts or replaces the record.
    func save(_ record: TransferRecord) throws {
        var record = record
        record.updatedDate = Date()
        try db().execute("""
            INSERT OR REPLACE INTO \(Self.table) (\(Self.columns))
            VALUES (:id, :session, :task, :kind, :state, :url, :body, :owns, :destination, :resume, :created, :updated);
            """, bindings: ["id": record.id.uuidString,
                            "session": record.sessionIdentifier,
                            "task": record.taskIdentifier,
                            "kind": record.kind.rawValue,
                            "state": record.state.rawValue,
                            "url": record.url?.absoluteString,
                            "body": record.bodyFileURL?.absoluteString,
                            "owns": record.ownsBodyFile,
                            "destination": record.destinationURL?.absoluteString,
                            "resume": record.resumeDataURL?.absoluteString,
                            "created": record.createdDate.timeIntervalSince1970,
                            "updated": record.updatedDate.timeIntervalSince1970])
    }

    /// Fetches the record with the identifier.
    func fetch(_ id: TransferID) throws -> TransferRecord? {
        try db().query("SELECT \(Self.columns) FROM \(Self.table) WHERE TransferID = :id;",
                       bindings: ["id": id.uuidString],
                       map: Self.record(from:)).first
    }

    /// Fetches every record for the background session, oldest first.
    func fetchAll(sessionIdentifier: String) throws -> [TransferRecord] {
        try db().query("SELECT \(Self.columns) FROM \(Self.table) WHERE SessionIdentifier = :session ORDER BY CreatedDate;",
                       bindings: ["session": sessionIdentifier],
                       map: Self.record(from:))
    }

    /// Deletes the record with the identifier.  Deleting a missing record is not an error.
    func delete(_ id: TransferID) throws {
        try db().execute("DELETE FROM \(Self.table) WHERE TransferID = :id;", bindings: ["id": id.uuidString])
    }
}
