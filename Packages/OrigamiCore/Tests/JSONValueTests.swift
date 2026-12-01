import Foundation
import Testing
@testable import OrigamiCore

@Test func jsonValueRoundTrip() throws {
    let json = #"{"a":1,"b":[true,null,"x"],"c":{"d":2.5}}"#
    let value = try CanonicalJSON.decode(JSONValue.self, from: Data(json.utf8))
    #expect(value.objectValue?["a"] == .number(1))
    #expect(value.objectValue?["b"] == .array([.bool(true), .null, .string("x")]))
    #expect(String(decoding: try CanonicalJSON.encode(value), as: UTF8.self) == json)
}

@Test func canonicalEncodingIsOrderIndependent() throws {
    let a = JSONValue.object(["z": .number(1), "a": .string("x")])
    let b = JSONValue.object(["a": .string("x"), "z": .number(1)])
    #expect(try CanonicalJSON.encode(a) == CanonicalJSON.encode(b))
}

@Test func sha256IsStable() {
    #expect(Digest.sha256("origami") == Digest.sha256(Data("origami".utf8)))
    #expect(Digest.sha256("").hasPrefix("e3b0c442"))
}
