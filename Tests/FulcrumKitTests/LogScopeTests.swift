import Foundation
import Testing
@testable import FulcrumKit

// MARK: - Construction: whole-instance is reachable only through the named door

@Test func anEmptyResourceSetCannotBecomeAScopeByAccident() {
    #expect(LogScope(resources: []) == nil)
    #expect(LogScope.wholeInstance.isWholeInstance)      // only the named door
}

@Test func theDefaultInitializerIsAlsoWholeInstance() {
    #expect(LogScope().isWholeInstance)
    #expect(LogScope() == LogScope.wholeInstance)
}

@Test func aNarrowScopeIsNotWholeInstance() throws {
    let narrow = try #require(LogScope(resources: ["auth-api"]))
    #expect(!narrow.isWholeInstance)
}

// MARK: - Matching

@Test func aWholeInstanceScopeMatchesEveryResourceAndANarrowOneMatchesOnlyItsOwn() throws {
    #expect(LogScope.wholeInstance.matches("anything"))
    let narrow = try #require(LogScope(resources: ["auth-api", "auth-redis"]))
    #expect(narrow.matches("auth-api"))
    #expect(!narrow.matches("platform-backend"))
}

// MARK: - Codable round trip, both shapes

@Test func aWholeInstanceScopeRoundTripsThroughCodable() throws {
    let encoded = try JSONEncoder().encode(LogScope.wholeInstance)
    let decoded = try JSONDecoder().decode(LogScope.self, from: encoded)
    #expect(decoded == LogScope.wholeInstance)
    #expect(decoded.isWholeInstance)
}

@Test func aNarrowScopeRoundTripsThroughCodableWithoutWidening() throws {
    let original = try #require(LogScope(resources: ["auth-api", "auth-redis"]))
    let encoded = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(LogScope.self, from: encoded)
    #expect(decoded == original)
    #expect(!decoded.isWholeInstance)
    #expect(decoded.resourceNames == ["auth-api", "auth-redis"])
}

// MARK: - Equality follows the resource set, not construction path

@Test func twoNarrowScopesWithTheSameResourcesAreEqual() throws {
    let a = try #require(LogScope(resources: ["auth-api", "auth-redis"]))
    let b = try #require(LogScope(resources: ["auth-redis", "auth-api"]))
    #expect(a == b)
}

// MARK: - Decoding refuses a corrupted "resources" payload, not just construction

@Test func decodingAResourcesPayloadWithAnEmptyResourceNamesArrayThrowsRatherThanWidening() throws {
    // Built as a literal JSON string, not round-tripped through this type's
    // own encoder — the encoder can never produce this shape (it only ever
    // emits `.resources` alongside a non-empty set), but data arriving from
    // disk, a hand edit, or an older build is under no such obligation. This
    // is exactly the payload a naive `resourceNames.isEmpty ? .wholeInstance
    // : .resources` decode-by-inference would accept and silently widen.
    let corrupted = Data("""
    {"kind":"resources","resourceNames":[]}
    """.utf8)

    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(LogScope.self, from: corrupted)
    }
}
