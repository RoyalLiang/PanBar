import Foundation
import GRDB

extension PortfolioRepository {
    func notes(scope: UUID?, includeOtherScopes: Bool = false) throws -> [DecisionNote] {
        try dbPool.read { db in
            let data: [Data]
            if includeOtherScopes {
                data = try Data.fetchAll(db, sql: "SELECT payload FROM reviewNote")
            } else {
                data = try Data.fetchAll(db, sql: "SELECT payload FROM reviewNote WHERE scope = ?",
                                         arguments: [scope?.uuidString ?? "all"])
            }
            let decoder = JSONDecoder()
            return try data.map { try decoder.decode(DecisionNote.self, from: $0) }.sorted { a, b in
                if (a.completed == nil) != (b.completed == nil) { return a.completed == nil }
                return a.followUp < b.followUp
            }
        }
    }

    func saveNote(_ note: DecisionNote, replacing old: DecisionNote? = nil) throws {
        guard note.valid, old.map({ note.preservesOrigin(of: $0) }) ?? true else { throw StoreError.invalidRecord }
        try dbPool.write { db in
            guard try Self.readNote(note.id, in: db) == old else { throw StoreError.changed }
            try db.execute(sql: """
                INSERT INTO reviewNote (id, scope, payload) VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET payload=excluded.payload
                """, arguments: [note.id.uuidString, note.scope?.uuidString ?? "all", try JSONEncoder().encode(note)])
        }
    }

    func removeNote(_ note: DecisionNote) throws {
        try dbPool.write { db in
            guard try Self.readNote(note.id, in: db) == note else { throw StoreError.changed }
            try db.execute(sql: "DELETE FROM reviewNote WHERE id=?", arguments: [note.id.uuidString])
        }
    }

    private static func readNote(_ id: UUID, in db: GRDB.Database) throws -> DecisionNote? {
        let data = try Data.fetchOne(db, sql: "SELECT payload FROM reviewNote WHERE id=?", arguments: [id.uuidString])
        return try data.map { try JSONDecoder().decode(DecisionNote.self, from: $0) }
    }
}
