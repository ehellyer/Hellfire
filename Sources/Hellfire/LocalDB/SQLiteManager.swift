//
//  SQLiteManager.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/27/24.
//

import Foundation
import SQLite3

internal enum SQLiteError: Error, Equatable {
    case openDatabase(message: String)
    case prepareStatement(message: String)
    case execution(message: String)
    case binding(message: String)
    case corruptRow(message: String)
    case databaseNotOpen
}

/// A thin wrapper over the SQLite3 C API.
///
/// `SQLiteManager` is deliberately not `Sendable`.  It is owned and serialized by an actor (see `TransferStore`), which is the
/// only way it should be reached from concurrent code.
internal final class SQLiteManager {

    //MARK: - SQLiteManager lifecycle

    deinit {
        self.close()
    }

    /// Opens (or creates) the database at the specified file URL.
    /// - Parameter databaseURL: File URL of the database.  The parent directory must already exist.
    /// - Throws: `SQLiteError.openDatabase` if the database cannot be opened.
    init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(databaseURL.path(percentEncoded: false), &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 returned \(result)"
            sqlite3_close(handle)
            throw SQLiteError.openDatabase(message: message)
        }
        self.dbHandle = handle

        // Write-ahead logging keeps readers and the writer from blocking each other and survives abrupt termination.
        try self.execute("PRAGMA journal_mode=WAL;")
        try self.execute("PRAGMA foreign_keys=ON;")
    }

    //MARK: - Private API

    private var dbHandle: OpaquePointer?
    private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Retrieves the last error message from the SQLite database.
    private var errorMessage: String {
        if let db = self.dbHandle, let errorPointer = sqlite3_errmsg(db) {
            return String(cString: errorPointer)
        } else {
            return "No error message available."
        }
    }

    private func prepare(_ sql: String, bindings: [String: (any Binding)?]) throws -> OpaquePointer? {
        guard let db = self.dbHandle else {
            throw SQLiteError.databaseNotOpen
        }

        var stmtHandle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmtHandle, nil) == SQLITE_OK else {
            throw SQLiteError.prepareStatement(message: errorMessage)
        }

        do {
            for (name, value) in bindings {
                let idx = try self.index(for: name, stmtHandle: stmtHandle)
                try self.bind(value, paramIdx: idx, stmtHandle: stmtHandle)
            }
        } catch {
            sqlite3_finalize(stmtHandle)
            throw error
        }
        return stmtHandle
    }

    private func index(for parameter: String, stmtHandle: OpaquePointer?) throws -> Int32 {
        let modifiedParameter = Self.parameter(parameter)
        let idx = sqlite3_bind_parameter_index(stmtHandle, modifiedParameter)
        guard idx > 0 else {
            throw SQLiteError.binding(message: "Parameter \(modifiedParameter) not found.")
        }
        return idx
    }

    private func bind(_ value: (any Binding)?, paramIdx: Int32, stmtHandle: OpaquePointer?) throws {
        switch value {
            case .none:
                sqlite3_bind_null(stmtHandle, paramIdx)
            case let value as Blob where value.bytes.count == 0:
                sqlite3_bind_zeroblob(stmtHandle, paramIdx, 0)
            case let value as Blob:
                sqlite3_bind_blob(stmtHandle, paramIdx, value.bytes, Int32(value.bytes.count), SQLITE_TRANSIENT)
            case let value as Double:
                sqlite3_bind_double(stmtHandle, paramIdx, value)
            case let value as Int64:
                sqlite3_bind_int64(stmtHandle, paramIdx, value)
            case let value as String:
                sqlite3_bind_text(stmtHandle, paramIdx, value, -1, SQLITE_TRANSIENT)
            case let value as Int:
                try self.bind(value.datatypeValue, paramIdx: paramIdx, stmtHandle: stmtHandle)
            case let value as Bool:
                try self.bind(value.datatypeValue, paramIdx: paramIdx, stmtHandle: stmtHandle)
            case .some(let value):
                throw SQLiteError.binding(message: "Failed to bind \(value)")
        }
    }

    //MARK: - Internal API

    /// The file URL of the open database.
    let databaseURL: URL

    /// Returns the named-parameter form of a column name, e.g. `RequestID` -> `:RequestID`.
    static func parameter(_ name: String) -> String {
        name.hasPrefix(":") ? name : ":\(name)"
    }

    /// Executes a statement that does not return rows (rows, if any, are ignored).
    /// - Parameters:
    ///   - sql: The SQL statement.
    ///   - bindings: Named parameter values keyed by parameter name, with or without the leading `:`.
    func execute(_ sql: String, bindings: [String: (any Binding)?] = [:]) throws {
        let stmtHandle = try self.prepare(sql, bindings: bindings)
        defer { sqlite3_finalize(stmtHandle) }

        var result = sqlite3_step(stmtHandle)
        while result == SQLITE_ROW {
            result = sqlite3_step(stmtHandle)
        }
        guard result == SQLITE_DONE else {
            throw SQLiteError.execution(message: errorMessage)
        }
    }

    /// Executes a query and maps every returned row.
    /// - Parameters:
    ///   - sql: The SQL query.
    ///   - bindings: Named parameter values.
    ///   - map: Converts a row to a value.  Throw `SQLiteError.corruptRow` if the row can't be converted.
    func query<T>(_ sql: String,
                  bindings: [String: (any Binding)?] = [:],
                  map: (SQLiteRow) throws -> T) throws -> [T] {
        let stmtHandle = try self.prepare(sql, bindings: bindings)
        defer { sqlite3_finalize(stmtHandle) }

        var rows: [T] = []
        var result = sqlite3_step(stmtHandle)
        while result == SQLITE_ROW {
            rows.append(try map(SQLiteRow(stmtHandle: stmtHandle)))
            result = sqlite3_step(stmtHandle)
        }
        guard result == SQLITE_DONE else {
            throw SQLiteError.execution(message: errorMessage)
        }
        return rows
    }

    /// Runs `body` inside a transaction, rolling back if it throws.
    func transaction(_ body: () throws -> Void) throws {
        try self.execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try body()
            try self.execute("COMMIT;")
        } catch {
            try? self.execute("ROLLBACK;")
            throw error
        }
    }

    /// The schema version stored in the database header (`PRAGMA user_version`).
    func userVersion() throws -> Int {
        let versions = try self.query("PRAGMA user_version;") { Int($0.int64(at: 0)) }
        return versions.first ?? 0
    }

    /// Sets the schema version stored in the database header.
    func setUserVersion(_ version: Int) throws {
        try self.execute("PRAGMA user_version = \(version);")
    }

    /// Returns true if a table with the name exists.
    func tableExists(_ name: String) throws -> Bool {
        let rows = try self.query("SELECT name FROM sqlite_master WHERE type='table' AND name=:name;",
                                  bindings: ["name": name]) { $0.string(at: 0) }
        return rows.isEmpty == false
    }

    /// Closes the database connection.
    func close() {
        if let db = self.dbHandle {
            sqlite3_close_v2(db)
            self.dbHandle = nil
        }
    }
}

/// A read-only view of the current row of a statement, valid only inside the `query` map closure.
internal struct SQLiteRow {

    fileprivate let stmtHandle: OpaquePointer?

    func isNull(at column: Int32) -> Bool {
        sqlite3_column_type(stmtHandle, column) == SQLITE_NULL
    }

    func string(at column: Int32) -> String? {
        guard let text = sqlite3_column_text(stmtHandle, column) else { return nil }
        return String(cString: text)
    }

    func int64(at column: Int32) -> Int64 {
        sqlite3_column_int64(stmtHandle, column)
    }

    func double(at column: Int32) -> Double {
        sqlite3_column_double(stmtHandle, column)
    }
}
