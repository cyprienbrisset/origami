import Foundation

/// Journal d'une construction BuildKit (`POST /build?version=2`).
///
/// Le moteur y envoie sa progression en messages `{"id":"moby.buildkit.trace","aux":"<base64>"}`,
/// dont le contenu est un `StatusResponse` protobuf de BuildKit : étapes (vertex), et sortie de
/// chaque étape. On n'en lit que ce qu'affiche `docker build --progress=plain` : nom de l'étape,
/// « CACHED », sortie, erreur. Lecteur protobuf minimal : varints et champs délimités.
enum BuildKitTrace {
    /// Lignes lisibles tirées d'un message de progression.
    static func lines(_ data: Data, names: inout [String: Int]) -> [String] {
        var lines: [String] = []
        for (field, value) in fields(data) {
            guard case .bytes(let message) = value else { continue }
            switch field {
            case 1: // Vertex : digest (1), nom (3), en cache (4), terminé (6), erreur (7)
                var digest = "", name = "", cached = false, completed = false, error = ""
                for (key, item) in fields(message) {
                    switch (key, item) {
                    case (1, .bytes(let text)): digest = String(decoding: text, as: UTF8.self)
                    case (3, .bytes(let text)): name = String(decoding: text, as: UTF8.self)
                    case (4, .varint(let flag)): cached = flag != 0
                    case (6, .bytes): completed = true
                    case (7, .bytes(let text)): error = String(decoding: text, as: UTF8.self)
                    default: break
                    }
                }
                guard !name.isEmpty else { continue }
                let number = names[digest] ?? (names.count + 1)
                let first = names[digest] == nil
                names[digest] = number
                if first { lines.append("#\(number) \(name)") }
                if cached { lines.append("#\(number) CACHED") } else if !error.isEmpty { lines.append("#\(number) ERREUR : \(error)") }
                else if completed && !first { lines.append("#\(number) terminé") }
            case 3: // VertexLog : vertex (1), msg (4)
                var digest = "", text = ""
                for (key, item) in fields(message) {
                    if case .bytes(let bytes) = item {
                        if key == 1 { digest = String(decoding: bytes, as: UTF8.self) }
                        if key == 4 { text = String(decoding: bytes, as: UTF8.self) }
                    }
                }
                let prefix = names[digest].map { "#\($0) " } ?? ""
                lines += text.split(separator: "\n", omittingEmptySubsequences: true).map { prefix + $0 }
            default:
                break
            }
        }
        return lines
    }

    enum Value { case varint(UInt64), bytes(Data), other }

    /// Champs de premier niveau d'un message protobuf (s'arrête au premier octet illisible).
    static func fields(_ data: Data) -> [(Int, Value)] {
        let bytes = [UInt8](data)
        var index = 0
        var result: [(Int, Value)] = []
        func varint() -> UInt64? {
            var value: UInt64 = 0, shift: UInt64 = 0
            while index < bytes.count, shift < 64 {
                let byte = bytes[index]
                index += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        while index < bytes.count {
            guard let key = varint() else { break }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = varint() else { return result }
                result.append((field, .varint(value)))
            case 1:
                index += 8
                result.append((field, .other))
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - index) else { return result }
                result.append((field, .bytes(Data(bytes[index..<index + Int(length)]))))
                index += Int(length)
            case 5:
                index += 4
                result.append((field, .other))
            default:
                return result
            }
        }
        return result
    }
}
