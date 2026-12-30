import XCTest

/// Checks the app's version and build number against the scheme in docs/versioning.md,
/// which keeps the numbers valid for the App Store, Microsoft Store and Google Play.
final class VersionNumberTests: XCTestCase {
    /// The build number is `(major × 100 + minor).patch.build`, so it must agree with the version.
    func testBuildNumberMatchesVersion() throws {
        // The tests are hosted in the app, so the main bundle is the app itself.
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let versionText = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        let buildNumberText = try XCTUnwrap(info["CFBundleVersion"] as? String)
        let version = try numbers(in: versionText)
        let buildNumber = try numbers(in: buildNumberText)

        // Two digits each is what lets the parts be packed into one Google Play versionCode.
        XCTAssertTrue(version.allSatisfy { (0...99).contains($0) }, versionText)
        XCTAssertTrue((1...99).contains(buildNumber[2]), buildNumberText)

        // Apple wants the first part of the build number above zero, which rules out 0.0.x.
        XCTAssertGreaterThan(buildNumber[0], 0)
        XCTAssertEqual(buildNumber[0], version[0] * 100 + version[1])
        XCTAssertEqual(buildNumber[1], version[2])
    }

    /// Splits "1.2.3" into its three numbers, failing on any other shape.
    private func numbers(in text: String) throws -> [Int] {
        let parts = try text.split(separator: ".", omittingEmptySubsequences: false).map { try XCTUnwrap(Int($0), text) }
        // Stop here on a wrong count, so the caller can index the parts safely.
        guard parts.count == 3 else {
            throw VersionTextError.wrongPartCount(text)
        }
        return parts
    }

    /// Thrown when a version text does not have exactly three parts.
    private enum VersionTextError: Error { case wrongPartCount(String) }
}
