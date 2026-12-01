import Foundation
import OrigamiBranching
import OrigamiDomain
import OrigamiEngine
import OrigamiPress

/// La vérification `schema` vit dans OrigamiPress (partagée avec l'application) ; la CLI et le
/// serveur MCP y branchent le trousseau et le moteur local, s'il tourne.
extension SchemaCheck {
    static func diagram(_ origamist: Origamist, _ sheet: Sheet, _ request: InterlockRequest) async -> SchemaDiagram? {
        let engine = FileManager.default.fileExists(atPath: EngineLocator.socketPath) ? DockerEngine(socketPath: EngineLocator.socketPath) : nil
        return await diagram(origamist, sheet, request, secrets: KeychainSecretStore(), engine: engine)
    }
}
