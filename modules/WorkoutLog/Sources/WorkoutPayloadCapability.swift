import Foundation

/// Legacy version labels promise the old strict exercise shape, including the absence of null new keys.
/// Validate that promise before upgrading or importing, without re-encoding any stored bytes.
func requireLegacyWorkoutPayload(_ data: Data) throws {
    _ = try JSONDecoder().decode(WorkoutRevision.self, from: data)
    guard let revision = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let exercises = revision["exercises"] as? [[String: Any]]
    else {
        throw WorkoutError(
            "invalid-legacy-payload", "A legacy workout revision has an invalid shape.")
    }
    guard revision["activity"] as? String != WorkoutActivity.soccer.rawValue,
        exercises.allSatisfy({ $0["exerciseId"] == nil && $0["sets"] == nil })
    else {
        throw WorkoutError(
            "unsupported-payload-capability",
            "Soccer and explicit set details require the new schema and archive version.")
    }
}
