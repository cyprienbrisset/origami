#!/bin/sh
# Kubernetes (k3s), seulement si Kubernetes est activé dans les réglages (origami.k8s=1).
# Runtime Docker (--docker) : les images construites ou téléchargées avec docker servent directement
# aux pods, et les pods apparaissent comme des conteneurs. Données sur le disque de données.
if ! tr ' ' '\n' < /etc/origami/cmdline | grep -qx 'origami.k8s=1'; then
    # Relancé par l'init : il ne fait rien tant que Kubernetes est désactivé.
    exec sleep 2147483647
fi
if [ -e /run/origami/disk-failed ]; then
    exec sleep 600
fi
# Docker d'abord : k3s s'en sert comme runtime.
for _ in $(seq 1 120); do [ -S /var/run/docker.sock ] && break; sleep 0.5; done
echo "origami[k3s]: [$(cut -d" " -f1 /proc/uptime) s] démarrage de Kubernetes" > /dev/console
mkdir -p /var/lib/origami/k3s
# API sur le port 26443 (relayé sur localhost:26443 du Mac) ; pas d'ingress ni de metrics-server
# (mémoire) ; LoadBalancer par servicelb, stockage local par local-path.
exec /usr/local/bin/k3s server --docker --data-dir=/var/lib/origami/k3s \
    --write-kubeconfig=/var/lib/origami/k3s/kubeconfig.yaml --write-kubeconfig-mode=600 \
    --https-listen-port=26443 --tls-san=localhost --tls-san=127.0.0.1 \
    --node-name=origami --disable=traefik,metrics-server --log=/var/lib/origami/k3s/k3s.log
