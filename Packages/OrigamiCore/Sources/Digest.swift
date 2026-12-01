import CryptoKit
import Foundation

public enum Digest {
    /// Empreinte SHA-256 en hexadécimal minuscule.
    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(_ string: String) -> String {
        sha256(Data(string.utf8))
    }
}
