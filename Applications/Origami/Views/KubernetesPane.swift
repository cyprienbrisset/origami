import OrigamiEngine
import SwiftUI

/// Réglages › Kubernetes : un cluster k3s dans la VM, sur le runtime Docker du moteur.
struct KubernetesPane: View {
    @Environment(EngineDesk.self) private var desk
    @Binding var enabled: Bool
    /// Valeur enregistrée (celle du moteur en marche, si on ne l'a pas redémarré depuis).
    let saved: Bool
    @State private var state: KubeState?

    var body: some View {
        Text("Un cluster Kubernetes (k3s) dans la machine virtuelle. Il partage les images de Docker : une image construite ou téléchargée avec docker sert directement aux pods, sans registre.")
            .font(Kami.font(12)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Activer Kubernetes", isOn: $enabled).toggleStyle(.checkbox).font(Kami.font(13, .bold))
            Text("Environ 500 Mio de mémoire de plus dans la VM. Appliqué au prochain démarrage du moteur (« Enregistrer et redémarrer »).")
                .font(Kami.font(11.5)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true).padding(.leading, 20)
        }
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(status).font(Kami.font(12.5))
        }
        .task(id: desk.connection) { await poll() }
        if saved {
            Text("Utilisation").font(Kami.font(13, .bold))
            Text(verbatim: """
            kubectl config use-context origami
            kubectl get pods --all-namespaces
            kubectl create deployment web --image=nginx:alpine
            kubectl expose deployment web --type=LoadBalancer --port=8080 --target-port=80
            curl http://localhost:8080
            """)
            .font(Kami.mono(11.5))
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Kami.sheetBack.opacity(0.4)))
            Text("Le contexte « origami » est ajouté à ~/.kube/config dès que le cluster est prêt (API sur localhost:26443). Un service LoadBalancer est joignable sur localhost à son port ; les pods apparaissent dans Conteneurs (« Afficher les conteneurs gérés par Kubernetes »). kubectl s'installe avec brew install kubectl.")
                .font(Kami.font(11.5)).foregroundStyle(Kami.inkSoft).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var status: String {
        guard case .connected = desk.connection else { return "Moteur arrêté" }
        guard let state else { return "État inconnu (système invité plus ancien : redémarrez le moteur)" }
        if !state.enabled { return enabled ? "Désactivé dans le moteur en marche : redémarrez-le pour l'activer" : "Désactivé" }
        if !enabled { return "En marche, désactivé au prochain redémarrage" }
        return state.ready ? "Prêt\(state.version.map { " (\($0))" } ?? "")" : "Démarrage du cluster…"
    }

    private var color: Color {
        guard let state, state.enabled else { return Kami.inkFaint }
        return state.ready ? Kami.added : Kami.kin
    }

    private func poll() async {
        while !Task.isCancelled {
            if case .connected = desk.connection, let guest = SocketWorkshopDesk.standard() {
                state = try? await guest.kubeState()
            } else {
                state = nil
            }
            // Pendant le démarrage du cluster, l'état change vite ; ensuite, rarement.
            try? await Task.sleep(for: .seconds(state?.enabled == true && state?.ready == false ? 2 : 10))
        }
    }
}
