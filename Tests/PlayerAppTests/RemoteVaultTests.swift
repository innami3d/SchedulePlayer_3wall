import XCTest
@testable import GeoBoxPlayer

final class RemoteVaultTests: XCTestCase {
    func testKeychainLifecycle() async throws {
        let vault = RemoteVault(service: "GeoBoxPlayer.test." + UUID().uuidString)
        let url = URL(string: "wss://example.invalid/api/relay")!
        let first = RemoteCredentials(url: url, key: UUID().uuidString)
        let second = RemoteCredentials(url: url, key: UUID().uuidString)
        let initial = try await vault.read()
        XCTAssertNil(initial)
        try await vault.save(first)
        let saved = try await vault.read()
        XCTAssertEqual(saved, first)
        try await vault.save(second)
        let updated = try await vault.read()
        XCTAssertEqual(updated, second)
        try await vault.remove()
        let deleted = try await vault.read()
        XCTAssertNil(deleted)
    }
}
