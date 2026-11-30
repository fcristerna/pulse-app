import Foundation

@main
struct ExerciseCatalogChecks {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static func require(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(description: message) }
    }
    static func ids(_ entries: [CatalogExercise]) -> [String] { entries.map(\.id) }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw Failure(
                description: "Usage: catalog-checks /path/to/Resources/ExerciseCatalog.v1.json")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let index = try ExerciseCatalogIndex(data: data)
        let original = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var passed: [String] = []
        func test(_ name: String, _ body: () throws -> Void) throws {
            try body()
            passed.append(name)
        }
        func rejects(_ expected: String, _ edit: (inout [String: Any]) -> Void) throws {
            var changed = original
            edit(&changed)
            let mutated = try JSONSerialization.data(withJSONObject: changed)
            do {
                _ = try ExerciseCatalogIndex(data: mutated)
                throw Failure(description: "Invalid catalog was accepted: " + expected)
            } catch let failure as CatalogValidationError {
                try require(
                    failure.code == expected, "Expected " + expected + ", got " + failure.code)
            }
        }
        func editExercise(
            _ object: inout [String: Any], at number: Int = 0,
            _ body: (inout [String: Any]) -> Void
        ) {
            var records = object["exercises"] as! [[String: Any]]
            body(&records[number]); object["exercises"] = records
        }

        try test("versioned resource and curated coverage") {
            try require(index.catalogVersion == "1.0.0", "Wrong data version")
            try require(index.entries.count == 74, "Expected the curated 74-entry revision")
            try require(
                index.equipmentFacets.count == 14 && index.muscleFacets.count == 12,
                "Facet definitions changed")
            let records = original["exercises"] as! [[String: Any]]
            try require(
                Set(records.map { $0["movementFamily"] as! String }) == [
                    "push", "pull", "legs", "core", "hybrid", "cardio",
                ],
                "Missing movement family")
            try require(
                (original["source"] as! [String: String])["kind"]
                    == "curated-descriptive-nomenclature", "Wrong source description")
        }
        try test("original ten identities and original art remain stable") {
            let expected = [
                "goblet-squat", "seated-cable-row", "lat-pulldown", "seated-lever-row",
                "rowing-ergometer",
                "barbell-bench-press", "dumbbell-overhead-press", "dumbbell-romanian-deadlift",
                "cable-triceps-pushdown", "dumbbell-biceps-curl",
            ]
            try require(
                Array(ids(index.entries).prefix(10)) == expected,
                "Original catalog identity/order changed")
            for id in expected.prefix(3) {
                try require(
                    index.exercise(id: id)?.illustration == "exercise-art-" + id,
                    "Original artwork key changed")
            }
            try require(
                index.exercise(id: "seated-cable-row")?.name == "Seated Cable Row",
                "Required display name changed")
            try require(
                index.exercise(id: "rowing-ergometer")?.name == "Indoor Rowing",
                "Required cardio name changed")
        }
        try test("common equipment-specific movements are present") {
            for id in [
                "barbell-back-squat", "leg-press", "push-up", "one-arm-dumbbell-row",
                "dumbbell-bench-press",
                "dumbbell-forward-lunge", "barbell-romanian-deadlift", "barbell-deadlift",
                "dumbbell-hammer-curl",
                "plank", "kettlebell-swing", "sled-push", "stationary-bike", "outdoor-run",
                "ski-ergometer",
            ] {
                try require(index.exercise(id: id) != nil, "Missing common movement: " + id)
            }
            try require(index.exercise(id: "not-a-known-id") == nil, "Unknown ID resolved")
        }
        try test("English, Spanish and Mexican regional exact aliases rank first") {
            let queries = [
                ("Seated Cable Row", "seated-cable-row"),
                ("remo sentado en polea", "seated-cable-row"),
                ("jalón al pecho", "lat-pulldown"), ("jalon al pecho", "lat-pulldown"),
                ("lagartijas", "push-up"), ("desplantes caminando", "walking-lunge"),
                ("curl martillo con mancuernas", "dumbbell-hammer-curl"),
                ("sentadilla búlgara", "bulgarian-split-squat"), ("remadora", "rowing-ergometer"),
            ]
            for (query, id) in queries {
                try require(index.search(query).first?.id == id, "Wrong first match for " + query)
            }
        }
        try test("accents, case, width, punctuation and whitespace are normalized for search") {
            try require(
                index.search("  JALÓN   AL PECHO ").first?.id == "lat-pulldown",
                "Accent/case/space folding failed")
            try require(
                index.search("Ｇｏｂｌｅｔ Ｓｑｕａｔ").first?.id == "goblet-squat", "Width folding failed")
            try require(
                index.search("lat-pulldown").first?.id == "lat-pulldown",
                "Search punctuation failed")
            try require(
                index.search("   ") == index.entries, "Blank search did not preserve catalog order")
            try require(
                index.search("a movement that is not in this catalog").isEmpty,
                "Unknown query was guessed")
        }
        try test("generic row search preserves distinct strength and cardio choices") {
            let broad = ids(index.search("remo"))
            try require(
                Array(broad.prefix(3)) == [
                    "seated-cable-row", "seated-lever-row", "rowing-ergometer",
                ],
                "Existing broad-search alternatives/rank changed")
            let seated = Set(ids(index.search("seated row")))
            try require(
                seated.contains("seated-cable-row") && seated.contains("seated-lever-row"),
                "Strength variants disappeared")
            try require(
                !seated.contains("rowing-ergometer"),
                "Generic strength rows were conflated with cardio")
            let deadlifts = Set(ids(index.search("peso muerto")))
            try require(
                deadlifts.contains("barbell-deadlift")
                    && deadlifts.contains("dumbbell-romanian-deadlift"),
                "Generic hinge search removed variants")
        }
        try test("equipment and muscle facets intersect after search") {
            let filtered = Set(
                ids(index.search("", equipmentID: "cable-machine", muscleID: "back")))
            try require(
                filtered.contains("seated-cable-row") && filtered.contains("lat-pulldown"),
                "Required cable/back matches missing")
            try require(
                !filtered.contains("seated-lever-row") && !filtered.contains("rowing-ergometer"),
                "Wrong machine/type passed facets")
            let narrowed = ids(
                index.search("jalon al pecho", equipmentID: "cable-machine", muscleID: "back"))
            try require(narrowed.first == "lat-pulldown", "Facet filtering lost rank")
            try require(
                index.search("lat pulldown", equipmentID: "barbell", muscleID: "back").isEmpty,
                "Equipment filter was ignored")
            try require(
                index.search("", equipmentID: "missing", muscleID: nil).isEmpty,
                "Unknown filter broadened results")
            try require(
                index.equipmentFacetIDs(for: "goblet-squat") == ["dumbbell", "kettlebell"],
                "Alternative equipment lost")
            try require(
                index.muscleFacetIDs(for: "lat-pulldown").contains("back"),
                "Muscle metadata missing")
        }
        try test("canonical lookup never performs alias or fuzzy identity inference") {
            try require(
                index.canonicalExercise(name: " Goblet squat ")?.id == "goblet-squat",
                "Canonical case/space lookup failed")
            try require(
                index.canonicalExercise(name: "Ｄｕｍｂｂｅｌｌ Ｂｉｃｅｐｓ Ｃｕｒｌ")?.id == "dumbbell-biceps-curl",
                "Canonical width lookup failed")
            for name in [
                "Seated row", "remo sentado en polea", "lagartijas", "bench press", "Lat-pulldown",
            ] {
                try require(
                    index.canonicalExercise(name: name) == nil,
                    "Alias/partial name manufactured identity: " + name)
            }
        }
        try test("recents use canonical full names, preserve order and deduplicate") {
            let recent = index.recents(
                from: ["Seated row", "Goblet squat", "LAT PULLDOWN", "Goblet Squat", "unknown"],
                limit: 4)
            try require(
                ids(recent) == ["goblet-squat", "lat-pulldown"],
                "Recents inferred alias identity or lost ordering")
            try require(
                ids(index.recents(from: ["Goblet Squat", "Lat Pulldown"], limit: 1)) == [
                    "goblet-squat"
                ], "Recent limit failed")
            try require(
                index.recents(from: ["Goblet Squat"], limit: 0).isEmpty, "Zero recent limit failed")
        }
        try test("every canonical and alias query is reachable without unstable ranking") {
            for record in original["exercises"] as! [[String: Any]] {
                let id = record["id"] as! String, name = record["name"] as! String
                try require(
                    index.search(name).first?.id == id, "Canonical query did not rank first: " + id)
                for values in (record["aliases"] as! [String: [String]]).values {
                    for alias in values {
                        try require(
                            index.search(alias).first?.id == id,
                            "Exact alias did not rank first: " + alias)
                    }
                }
            }
            for _ in 0..<5 {
                try require(
                    ids(index.search("remo")) == ids(index.search("remo")),
                    "Search order is not stable")
            }
        }

        try test("schema and version failures are explicit") {
            try rejects("unsupported-schema") { $0["schemaVersion"] = 2 }
            try rejects("invalid-schema") { $0["unknownTopLevel"] = true }
            try rejects("invalid-schema") { $0["schemaVersion"] = "1" }
            try rejects("invalid-version") { $0["catalogVersion"] = "latest" }
            try rejects("invalid-source") { object in
                var source = object["source"] as! [String: Any]; source["kind"] = "ai-inferred";
                object["source"] = source
            }
            try rejects("invalid-schema") { $0["exercises"] = [] }
        }
        try test("duplicate IDs and normalized canonical collisions are rejected") {
            try rejects("duplicate-id") { object in
                editExercise(&object, at: 1) { $0["id"] = "goblet-squat" }
            }
            try rejects("duplicate-name") { object in
                editExercise(&object, at: 1) { $0["name"] = "GOBLET SQUAT" }
            }
        }
        try test("exact aliases cannot ambiguously belong to two exercises") {
            try rejects("ambiguous-alias") { object in
                editExercise(&object, at: 1) { row in
                    var aliases = row["aliases"] as! [String: [String]];
                    aliases["es"] = ["sentadilla goblet"]; row["aliases"] = aliases
                }
            }
            try rejects("ambiguous-alias") { object in
                editExercise(&object, at: 1) { row in
                    var aliases = row["aliases"] as! [String: [String]];
                    aliases["es-MX"] = ["Goblet Squat"]; row["aliases"] = aliases
                }
            }
            try rejects("invalid-aliases") { object in
                editExercise(&object) { row in
                    var aliases = row["aliases"] as! [String: [String]];
                    aliases["es"] = ["sentadilla copa", "SENTADILLA CÓPA"]; row["aliases"] = aliases
                }
            }
            try rejects("invalid-aliases") { object in
                editExercise(&object) { row in
                    var aliases = row["aliases"] as! [String: [String]]; aliases["fr"] = ["squat"];
                    row["aliases"] = aliases
                }
            }
        }
        try test("facet and artwork references cannot escape the schema") {
            try rejects("invalid-facet-reference") { object in
                editExercise(&object) { $0["equipmentFacetIDs"] = ["not-defined"] }
            }
            try rejects("invalid-facet-reference") { object in
                editExercise(&object) { $0["muscleFacetIDs"] = [] }
            }
            try rejects("invalid-facet-reference") { object in
                editExercise(&object) { $0["equipmentFacetIDs"] = ["dumbbell", "dumbbell"] }
            }
            try rejects("invalid-illustration") { object in
                editExercise(&object) { $0["illustration"] = "../private-file" }
            }
            try rejects("invalid-illustration") { object in
                editExercise(&object) { $0["illustration"] = "https://example.invalid/art" }
            }
            try rejects("invalid-schema") { object in
                editExercise(&object) { $0["repetitions"] = 12 }
            }
            try rejects("invalid-family") { object in
                editExercise(&object) { $0["movementFamily"] = "prescription" }
            }
        }
        try test("missing unreadable malformed resources fail gracefully with custom recovery") {
            let missing = CatalogLoadState.load { nil }
            try require(
                missing.index == nil && missing.errorCode == "missing-resource"
                    && missing.message != nil, "Missing resource silently accepted")
            let malformed = CatalogLoadState.load { Data("not json".utf8) }
            try require(
                malformed.index == nil && malformed.errorCode == "invalid-json"
                    && malformed.message != nil, "Malformed resource silently accepted")
            let unreadable = CatalogLoadState.load {
                throw Failure(description: "Synthetic read failure")
            }
            try require(
                unreadable.index == nil && unreadable.errorCode == "unreadable-resource"
                    && unreadable.message != nil, "Read failure silently accepted")
            let valid = CatalogLoadState.load { data }
            try require(
                valid.index?.entries.count == 74 && valid.message == nil && valid.errorCode == nil,
                "Valid resource failed")
        }

        let summary: [String: Any] = [
            "status": "PASS", "catalogVersion": index.catalogVersion,
            "entries": index.entries.count,
            "equipmentFacets": index.equipmentFacets.count,
            "muscleFacets": index.muscleFacets.count,
            "groups": passed.count, "checks": passed,
            "scope": "Pure synthetic catalog checks; no UI/device/network",
        ]
        print(
            String(
                data: try JSONSerialization.data(
                    withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]),
                encoding: .utf8)!)
    }
}
