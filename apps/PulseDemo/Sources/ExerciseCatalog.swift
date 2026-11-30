import Foundation

public struct CatalogExercise: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let equipment: String
    public let muscleGroup: String
    public let illustration: String?

    public init(
        id: String, name: String, equipment: String, muscleGroup: String,
        illustration: String? = nil
    ) {
        self.id = id; self.name = name; self.equipment = equipment
        self.muscleGroup = muscleGroup; self.illustration = illustration
    }
}

public struct CatalogFacet: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// A missing/invalid resource yields an empty catalog and explicit recovery.
public enum ExerciseCatalog {
    private static let loaded = CatalogLoadState.load {
        guard let url = Bundle.main.url(forResource: "ExerciseCatalog.v1", withExtension: "json")
        else { return nil }
        return try Data(contentsOf: url)
    }

    public static var entries: [CatalogExercise] { loaded.index?.entries ?? [] }
    public static var equipmentFacets: [CatalogFacet] { loaded.index?.equipmentFacets ?? [] }
    public static var muscleFacets: [CatalogFacet] { loaded.index?.muscleFacets ?? [] }
    public static var catalogVersion: String? { loaded.index?.catalogVersion }
    public static var loadError: String? { loaded.message }

    public static func search(_ query: String) -> [CatalogExercise] {
        search(query, equipmentID: nil, muscleID: nil)
    }

    public static func search(_ query: String, equipmentID: String?, muscleID: String?)
        -> [CatalogExercise]
    {
        loaded.index?.search(query, equipmentID: equipmentID, muscleID: muscleID) ?? []
    }

    public static func exercise(id: String) -> CatalogExercise? { loaded.index?.exercise(id: id) }

    /// Full normalized canonical names only; aliases never resolve saved identity.
    public static func canonicalExercise(name: String) -> CatalogExercise? {
        loaded.index?.canonicalExercise(name: name)
    }

    public static func recents(from names: [String], limit: Int = 4) -> [CatalogExercise] {
        loaded.index?.recents(from: names, limit: limit) ?? []
    }

    public static func equipmentFacetIDs(for exerciseID: String) -> [String] {
        loaded.index?.equipmentFacetIDs(for: exerciseID) ?? []
    }

    public static func muscleFacetIDs(for exerciseID: String) -> [String] {
        loaded.index?.muscleFacetIDs(for: exerciseID) ?? []
    }
}

// Injectable, immutable internals allow pure checks without altering an app bundle.
struct CatalogLoadState: Sendable {
    let index: ExerciseCatalogIndex?
    let errorCode: String?
    var message: String? {
        index == nil ? "The exercise list is unavailable. Add a custom exercise to continue." : nil
    }

    static func load(_ provider: () throws -> Data?) -> CatalogLoadState {
        do {
            guard let data = try provider() else {
                return CatalogLoadState(index: nil, errorCode: "missing-resource")
            }
            return CatalogLoadState(index: try ExerciseCatalogIndex(data: data), errorCode: nil)
        } catch let error as CatalogValidationError {
            return CatalogLoadState(index: nil, errorCode: error.code)
        } catch {
            return CatalogLoadState(index: nil, errorCode: "unreadable-resource")
        }
    }
}

struct CatalogValidationError: Error, CustomStringConvertible {
    let code: String
    let description: String
}

private struct CatalogSource: Decodable, Sendable { let kind: String; let description: String }
private struct FacetRecord: Decodable, Sendable {
    let id: String
    let name: String
    let aliases: [String: [String]]
}
private struct ExerciseRecord: Decodable, Sendable {
    let id: String
    let name: String
    let equipment: String
    let muscleGroup: String
    let movementFamily: String
    let equipmentFacetIDs: [String]
    let muscleFacetIDs: [String]
    let aliases: [String: [String]]
    let illustration: String?
    var exercise: CatalogExercise {
        CatalogExercise(
            id: id, name: name, equipment: equipment, muscleGroup: muscleGroup,
            illustration: illustration)
    }
}
private struct CatalogDocument: Decodable, Sendable {
    let schemaVersion: Int
    let catalogVersion: String
    let source: CatalogSource
    let equipmentFacets: [FacetRecord]
    let muscleFacets: [FacetRecord]
    let exercises: [ExerciseRecord]
}

private func catalogRequire(_ condition: Bool, _ code: String, _ message: String) throws {
    if !condition { throw CatalogValidationError(code: code, description: message) }
}

private func canonicalCatalogKey(_ text: String) -> String {
    let locale = Locale(identifier: "en_US_POSIX")
    return text.precomposedStringWithCanonicalMapping
        .folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale
        )
        .lowercased(with: locale)
        .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(
            separator: " ")
}

private func catalogSearchKey(_ text: String) -> String {
    canonicalCatalogKey(text).components(separatedBy: CharacterSet.alphanumerics.inverted)
        .filter { !$0.isEmpty }.joined(separator: " ")
}

private func catalogString(_ value: String) -> Bool {
    !value.isEmpty && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
        && value.rangeOfCharacter(from: .controlCharacters) == nil
}

private func catalogSlug(_ value: String) -> Bool {
    value.range(of: #"^[a-z0-9]+(?:-[a-z0-9]+)*$"#, options: .regularExpression) != nil
}

private func catalogKeys(
    _ value: Any, required: Set<String>, optional: Set<String> = [], path: String
) throws {
    guard let object = value as? [String: Any] else {
        throw CatalogValidationError(
            code: "invalid-schema", description: "Expected object at " + path)
    }
    let keys = Set(object.keys)
    try catalogRequire(
        required.isSubset(of: keys) && keys.isSubset(of: required.union(optional)),
        "invalid-schema", "Missing or unknown fields at " + path)
}

private func validateAliases(_ aliases: [String: [String]], path: String) throws {
    let locales = Set(aliases.keys)
    try catalogRequire(
        Set(["en", "es"]).isSubset(of: locales)
            && locales.isSubset(of: ["en", "es", "es-MX"]),
        "invalid-aliases", "Unsupported or missing alias locale at " + path)
    for (locale, values) in aliases {
        let keys = values.map(catalogSearchKey)
        try catalogRequire(
            values.allSatisfy(catalogString) && keys.allSatisfy { !$0.isEmpty }
                && Set(keys).count == keys.count,
            "invalid-aliases", "Empty or duplicate alias in " + path + "." + locale)
    }
}

struct ExerciseCatalogIndex: Sendable {
    let catalogVersion: String
    let entries: [CatalogExercise]
    let equipmentFacets: [CatalogFacet]
    let muscleFacets: [CatalogFacet]
    private let byID: [String: CatalogExercise]
    private let byCanonicalName: [String: CatalogExercise]
    private let records: [String: ExerciseRecord]
    private let documents: [SearchDocument]

    init(data: Data) throws {
        try catalogRequire(
            data.count <= 2_000_000, "invalid-schema", "Catalog exceeds the supported size")
        let raw: Any
        do { raw = try JSONSerialization.jsonObject(with: data) } catch {
            throw CatalogValidationError(
                code: "invalid-json", description: "Catalog is not valid JSON")
        }
        try catalogKeys(
            raw,
            required: [
                "schemaVersion", "catalogVersion", "source", "equipmentFacets", "muscleFacets",
                "exercises",
            ], path: "catalog")
        let object = raw as! [String: Any]
        try catalogKeys(object["source"] as Any, required: ["kind", "description"], path: "source")
        for key in ["equipmentFacets", "muscleFacets"] {
            guard let values = object[key] as? [Any] else {
                throw CatalogValidationError(
                    code: "invalid-schema", description: "Expected facet array")
            }
            for value in values {
                try catalogKeys(value, required: ["id", "name", "aliases"], path: key)
            }
        }
        guard let rawExercises = object["exercises"] as? [Any] else {
            throw CatalogValidationError(
                code: "invalid-schema", description: "Expected exercises array")
        }
        for value in rawExercises {
            try catalogKeys(
                value,
                required: [
                    "id", "name", "equipment", "muscleGroup", "movementFamily", "equipmentFacetIDs",
                    "muscleFacetIDs", "aliases",
                ], optional: ["illustration"], path: "exercises")
        }
        let document: CatalogDocument
        do { document = try JSONDecoder().decode(CatalogDocument.self, from: data) } catch {
            throw CatalogValidationError(
                code: "invalid-schema", description: "Invalid catalog field type")
        }
        try catalogRequire(
            document.schemaVersion == 1, "unsupported-schema", "Unsupported catalog schema version")
        try catalogRequire(
            document.catalogVersion.range(
                of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
            "invalid-version", "Catalog version must use major.minor.patch")
        try catalogRequire(
            document.source.kind == "curated-descriptive-nomenclature"
                && catalogString(document.source.description),
            "invalid-source", "Catalog must identify its descriptive source")
        try catalogRequire(
            !document.exercises.isEmpty && document.exercises.count <= 1000,
            "invalid-schema", "Catalog must contain between 1 and 1000 exercises")
        for facets in [document.equipmentFacets, document.muscleFacets] {
            try catalogRequire(
                !facets.isEmpty && Set(facets.map(\.id)).count == facets.count,
                "duplicate-facet", "Facet IDs must be nonempty and unique")
            try catalogRequire(
                Set(facets.map { canonicalCatalogKey($0.name) }).count == facets.count,
                "duplicate-facet", "Facet names must be unique")
            for facet in facets {
                try catalogRequire(
                    catalogSlug(facet.id) && catalogString(facet.name), "invalid-facet",
                    "Invalid facet identifier/name")
                try validateAliases(facet.aliases, path: "facet " + facet.id)
            }
        }
        let equipmentIDs = Set(document.equipmentFacets.map(\.id))
        let muscleIDs = Set(document.muscleFacets.map(\.id))
        let families: Set<String> = ["push", "pull", "legs", "core", "hybrid", "cardio"]
        var ids = Set<String>(), canonicalNames = Set<String>(), searchNames = Set<String>()
        var phraseOwners: [String: String] = [:]
        for record in document.exercises {
            try catalogRequire(
                catalogSlug(record.id) && ids.insert(record.id).inserted, "duplicate-id",
                "Invalid or duplicate exercise ID")
            try catalogRequire(
                [record.name, record.equipment, record.muscleGroup].allSatisfy(catalogString),
                "invalid-entry", "Exercise display fields must be nonempty trimmed text")
            try catalogRequire(
                canonicalNames.insert(canonicalCatalogKey(record.name)).inserted
                    && searchNames.insert(catalogSearchKey(record.name)).inserted,
                "duplicate-name", "Canonical names must be unambiguous")
            try catalogRequire(
                families.contains(record.movementFamily), "invalid-family",
                "Unknown movement family")
            try catalogRequire(
                !record.equipmentFacetIDs.isEmpty && !record.muscleFacetIDs.isEmpty
                    && Set(record.equipmentFacetIDs).count == record.equipmentFacetIDs.count
                    && Set(record.muscleFacetIDs).count == record.muscleFacetIDs.count
                    && Set(record.equipmentFacetIDs).isSubset(of: equipmentIDs)
                    && Set(record.muscleFacetIDs).isSubset(of: muscleIDs),
                "invalid-facet-reference", "Unknown, duplicate or missing exercise facet")
            try validateAliases(record.aliases, path: record.id)
            if let art = record.illustration {
                try catalogRequire(
                    art.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,95}$"#, options: .regularExpression)
                        != nil,
                    "invalid-illustration", "Illustration must be a bundled asset name")
            }
            let phrases = [record.name] + record.aliases.values.flatMap { $0 }
            for phrase in phrases {
                let key = catalogSearchKey(phrase)
                if let previous = phraseOwners[key], previous != record.id {
                    throw CatalogValidationError(
                        code: "ambiguous-alias",
                        description: "An exact name/alias belongs to multiple exercises")
                }
                phraseOwners[key] = record.id
            }
        }
        let exercises = document.exercises.map(\.exercise)
        catalogVersion = document.catalogVersion
        entries = exercises
        equipmentFacets = document.equipmentFacets.map { CatalogFacet(id: $0.id, name: $0.name) }
        muscleFacets = document.muscleFacets.map { CatalogFacet(id: $0.id, name: $0.name) }
        byID = Dictionary(uniqueKeysWithValues: exercises.map { ($0.id, $0) })
        byCanonicalName = Dictionary(
            uniqueKeysWithValues: exercises.map { (canonicalCatalogKey($0.name), $0) })
        records = Dictionary(uniqueKeysWithValues: document.exercises.map { ($0.id, $0) })
        let equipmentDefinitions = Dictionary(
            uniqueKeysWithValues: document.equipmentFacets.map { ($0.id, $0) })
        let muscleDefinitions = Dictionary(
            uniqueKeysWithValues: document.muscleFacets.map { ($0.id, $0) })
        documents = document.exercises.map { record in
            let facets =
                record.equipmentFacetIDs.compactMap { equipmentDefinitions[$0] }
                + record.muscleFacetIDs.compactMap { muscleDefinitions[$0] }
            let metadata =
                [record.equipment, record.muscleGroup]
                + facets.flatMap { [$0.name] + $0.aliases.values.flatMap { $0 } }
            return SearchDocument(record: record, metadata: metadata)
        }
    }

    func exercise(id: String) -> CatalogExercise? { byID[id] }
    func canonicalExercise(name: String) -> CatalogExercise? {
        byCanonicalName[canonicalCatalogKey(name)]
    }
    func equipmentFacetIDs(for id: String) -> [String] { records[id]?.equipmentFacetIDs ?? [] }
    func muscleFacetIDs(for id: String) -> [String] { records[id]?.muscleFacetIDs ?? [] }

    func recents(from names: [String], limit: Int = 4) -> [CatalogExercise] {
        guard limit > 0 else { return [] }
        var seen = Set<String>(), result: [CatalogExercise] = []
        for name in names {
            guard let exercise = canonicalExercise(name: name), seen.insert(exercise.id).inserted
            else { continue }
            result.append(exercise)
            if result.count == limit { break }
        }
        return result
    }

    func search(_ query: String, equipmentID: String? = nil, muscleID: String? = nil)
        -> [CatalogExercise]
    {
        if let equipmentID, !equipmentFacets.contains(where: { $0.id == equipmentID }) { return [] }
        if let muscleID, !muscleFacets.contains(where: { $0.id == muscleID }) { return [] }
        let phrase = catalogSearchKey(query)
        let tokens = phrase.split(separator: " ").map(String.init)
        return documents.enumerated().compactMap {
            ordinal, document -> (Int, Int, CatalogExercise)? in
            guard equipmentID.map({ document.equipmentIDs.contains($0) }) ?? true,
                muscleID.map({ document.muscleIDs.contains($0) }) ?? true,
                let rank = document.rank(phrase, tokens)
            else { return nil }
            return (rank, ordinal, document.exercise)
        }.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }.map { $0.2 }
    }

    private struct SearchDocument: Sendable {
        let exercise: CatalogExercise
        let canonical: String
        let aliases: Set<String>
        let phrases: [String]
        let tokens: Set<String>
        let equipmentIDs: Set<String>
        let muscleIDs: Set<String>

        init(record: ExerciseRecord, metadata: [String]) {
            exercise = record.exercise
            canonical = catalogSearchKey(record.name)
            aliases = Set(record.aliases.values.flatMap { $0 }.map(catalogSearchKey))
            phrases = Array(Set([canonical] + Array(aliases) + metadata.map(catalogSearchKey)))
                .sorted()
            tokens = Set(phrases.flatMap { $0.split(separator: " ").map(String.init) })
            equipmentIDs = Set(record.equipmentFacetIDs); muscleIDs = Set(record.muscleFacetIDs)
        }

        func rank(_ phrase: String, _ query: [String]) -> Int? {
            if phrase.isEmpty { return 0 }
            if canonical == phrase { return 0 }
            if aliases.contains(phrase) { return 1 }
            if phrases.contains(where: { $0.hasPrefix(phrase) }) { return 2 }
            if phrases.contains(where: { text in
                let words = text.split(separator: " ").map(String.init)
                return query.allSatisfy { token in words.contains(where: { $0.hasPrefix(token) }) }
            }) {
                return 3
            }
            if query.allSatisfy({ token in tokens.contains(where: { $0.hasPrefix(token) }) }) {
                return 4
            }
            return nil
        }
    }
}
