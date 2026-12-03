import Foundation
import Testing
@testable import OrigamiEngine

private let k3s = """
apiVersion: v1
clusters:
- cluster:
    certificate-authority-data: Q0E=
    server: https://127.0.0.1:26443
  name: default
contexts:
- context:
    cluster: default
    user: default
  name: default
current-context: default
kind: Config
users:
- name: default
  user:
    client-certificate-data: Q0VSVA==
    client-key-data: S0VZ
"""

@Test func theOrigamiContextJoinsAnExistingKubeconfigWithoutTouchingOthers() throws {
    let existing = """
    apiVersion: v1
    kind: Config
    current-context: work
    clusters:
    - name: work
      cluster: {server: "https://work.example:6443"}
    contexts:
    - name: work
      context: {cluster: work, user: work}
    users:
    - name: work
      user: {token: secret}
    """
    let merged = try KubeconfigFile.merge(k3s: k3s, into: existing)
    #expect(merged.contains("https://work.example:6443") && merged.contains("token: secret"))
    #expect(merged.contains("server: https://127.0.0.1:26443"))
    #expect(merged.contains("current-context: work"))
    // Une seconde fusion remplace le contexte « origami » au lieu de le dupliquer.
    let again = try KubeconfigFile.merge(k3s: k3s, into: merged)
    #expect(again.components(separatedBy: "name: origami").count - 1 == 3)
    // Sans configuration, « origami » devient le contexte courant.
    #expect(try KubeconfigFile.merge(k3s: k3s, into: nil).contains("current-context: origami"))
}

@Test func installWritesOnlyWhenTheContextChanges() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("kube-\(UUID().uuidString)/config").path
    #expect(try KubeconfigFile.install(k3s: k3s, path: path))
    #expect(try !KubeconfigFile.install(k3s: k3s, path: path))
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    #expect((attributes[.posixPermissions] as? Int) == 0o600)
}
