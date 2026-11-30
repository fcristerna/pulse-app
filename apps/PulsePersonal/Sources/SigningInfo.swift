import Foundation

/// Free Personal Team signing expires 7 days after the profile is issued. Pulse reads the embedded
/// profile so Data health can warn before the app stops launching.
enum SigningInfo {
    /// Nil for builds without an embedded profile, such as simulator or unsigned builds.
    static func profileExpiry(bundle: Bundle = .main) -> Date? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
            let data = try? Data(contentsOf: url)
        else { return nil }
        return expiry(fromProfile: data)
    }

    /// The profile is a signed container around a property list; only its ExpirationDate is read.
    static func expiry(fromProfile data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
            let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
            let object = try? PropertyListSerialization.propertyList(
                from: data[start.lowerBound..<end.upperBound],
                format: nil) as? [String: Any]
        else { return nil }
        return object["ExpirationDate"] as? Date
    }

    /// Days left are shown as a warning at or below this threshold.
    static let warningDays = 2
}
