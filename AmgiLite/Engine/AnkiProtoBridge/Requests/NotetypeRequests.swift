//
//  NotetypeRequests.swift
//  AnkiProtoBridge
//
//  Created by Vladimir Gusev on 08.05.2026.
//

import Foundation
public import AnkiBackend
public import AnkiKit
import AnkiProto
import SwiftProtobuf

// MARK: - getNotetypeNames

extension Request where Response == [NotetypeNameId] {
    /// Lists every notetype as `(id, name)` — the lightweight listing
    /// used by pickers and the templates browser.
    public static var notetypeNames: Self {
        .empty(
            serviceId: ServiceID.notetypes,
            methodId: NotetypesMethod.getNotetypeNames,
            decode: { bytes in
                let resp = try Anki_Notetypes_NotetypeNames(serializedBytes: bytes)
                return resp.entries.map(NotetypeNameId.init)
            }
        )
    }
}

// MARK: - getNotetype

extension Request where Response == Notetype {
    /// Fetches the full notetype (config, fields, templates) by id.
    public static func notetype(for id: NotetypeID) -> Self {
        .decoded(
            serviceId: ServiceID.notetypes,
            methodId: NotetypesMethod.getNotetype,
            encode: {
                var req = Anki_Notetypes_NotetypeId()
                req.ntid = id.rawValue
                return try req.serializedData()
            }
        )
    }
}

// MARK: - updateNotetype / removeNotetype

extension Request where Response == Void {
    /// Persists a modified notetype.
    public static func updateNotetype(_ notetype: Notetype) -> Self {
        Self(
            serviceId: ServiceID.notetypes,
            methodId: NotetypesMethod.updateNotetype,
            encode: { try notetype.toProto().serializedData() },
            decode: { _ in () }
        )
    }

    /// Removes a notetype and every card based on it.
    public static func removeNotetype(id: NotetypeID) -> Self {
        Self(
            serviceId: ServiceID.notetypes,
            methodId: NotetypesMethod.removeNotetype,
            encode: {
                var req = Anki_Notetypes_NotetypeId()
                req.ntid = id.rawValue
                return try req.serializedData()
            },
            decode: { _ in () }
        )
    }
}

// MARK: - addNotetype / notetypeNamesAndCounts (Lite-local patch)
//
// Upstream `AnkiProtoBridge` ships no factory for these two RPCs because the
// main app never creates or deletes notetypes. Lite's Phase 4 P1 does, so the
// factories live here as a deliberate Lite copy patch (see `Engine/AGENTS.md`
// "与上游的差异"): the backend already dispatches both methods — only the
// typed Swift wrappers were missing, so no Rust rebuild is involved.
//
// `addNotetype` hands the engine a notetype whose `id` is 0; the engine
// allocates the id and returns it. Fields/templates with `ord == nil` are
// appended and the engine writes the final ordinals, so the caller must
// re-read the notetype (E1/E3) — the same rule as `updateNotetype`.

extension Request where Response == NotetypeID {
    /// Creates a notetype and returns the engine-assigned id.
    public static func addNotetype(_ notetype: Notetype) -> Self {
        Self(
            serviceId: ServiceID.notetypes,
            methodId: NotetypesMethod.addNotetype,
            encode: { try notetype.toProto().serializedData() },
            decode: { bytes in
                let resp = try Anki_Collection_OpChangesWithId(serializedBytes: bytes)
                return NotetypeID(resp.id)
            }
        )
    }
}

/// One row of `getNotetypeNamesAndCounts`: the lightweight listing plus how
/// many notes use the notetype. `useCount` is a note count, so a delete
/// confirmation can state the real impact.
public struct NotetypeUseCount: Sendable, Equatable {
    public let id: NotetypeID
    public let name: String
    public let useCount: UInt32

    public init(id: NotetypeID, name: String, useCount: UInt32) {
        self.id = id
        self.name = name
        self.useCount = useCount
    }
}

extension Request where Response == [NotetypeUseCount] {
    /// Lists every notetype with its note count. Used by the note-type list
    /// (secondary text + delete confirmation).
    public static var notetypeNamesAndCounts: Self {
        .empty(
            serviceId: ServiceID.notetypes,
            methodId: NotetypesMethod.getNotetypeNamesAndCounts,
            decode: { bytes in
                let resp = try Anki_Notetypes_NotetypeUseCounts(serializedBytes: bytes)
                return resp.entries.map {
                    NotetypeUseCount(
                        id: NotetypeID($0.id),
                        name: $0.name,
                        useCount: $0.useCount
                    )
                }
            }
        )
    }
}
