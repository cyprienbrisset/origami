package main

// Kubernetes de l'invité (k3s, lancé par /etc/origami/k3s.sh quand origami.k8s=1) : état du nœud,
// configuration kubectl à recopier sur le Mac, et ports à relayer vers localhost (API et services
// LoadBalancer). Les ports sont aussi écrits dans /run/origami/kube-ports : forward-one.sh joint
// ceux-là par l'adresse du nœud, que kube-proxy sert (127.0.0.1 ne passe pas par ses règles).

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	k3sBinary   = "/usr/local/bin/k3s"
	kubeAPIPort = 26443
)

var (
	kubeconfigPath = "/var/lib/origami/k3s/kubeconfig.yaml"
	kubePortsFile  = "/run/origami/kube-ports"
)

func kubeEnabled() bool {
	line, err := os.ReadFile(cmdlinePath)
	return err == nil && strings.Contains(" "+strings.TrimSpace(string(line))+" ", " origami.k8s=1 ")
}

func kubectl(args ...string) ([]byte, error) {
	return runner.Run(k3sBinary, append([]string{"kubectl", "--kubeconfig", kubeconfigPath, "--request-timeout=5s"}, args...)...)
}

// Compte de service d'Origami (administrateur du cluster) : l'app et la CLI déploient les branches
// par l'API, avec son jeton, sans kubectl sur le Mac. Appliqué à chaque demande (idempotent).
const kubeAccount = `apiVersion: v1
kind: ServiceAccount
metadata: {name: origami, namespace: kube-system}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: origami}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: cluster-admin}
subjects: [{kind: ServiceAccount, name: origami, namespace: kube-system}]
---
apiVersion: v1
kind: Secret
type: kubernetes.io/service-account-token
metadata:
  name: origami-token
  namespace: kube-system
  annotations: {kubernetes.io/service-account.name: origami}
`

var kubeAccountFile = "/run/origami/kube-account.yaml"

func init() {
	register(Command{Name: "kube token", Usage: "kube token", Run: func([]string) (any, error) {
		if !kubeEnabled() {
			return nil, fmt.Errorf("Kubernetes n'est pas activé")
		}
		if err := os.WriteFile(kubeAccountFile, []byte(kubeAccount), 0o600); err != nil {
			return nil, err
		}
		if output, err := kubectl("apply", "-f", kubeAccountFile); err != nil {
			return nil, fmt.Errorf("compte de service : %v %s", err, strings.TrimSpace(string(output)))
		}
		// Le jeton est rempli par le contrôleur quelques instants après la création du secret.
		for attempt := 0; attempt < 20; attempt++ {
			output, err := kubectl("-n", "kube-system", "get", "secret", "origami-token", "-o", "json")
			var secret struct{ Data map[string]string }
			if err == nil && json.Unmarshal(output, &secret) == nil && secret.Data["token"] != "" {
				token, tokenErr := base64.StdEncoding.DecodeString(secret.Data["token"])
				authority, authorityErr := base64.StdEncoding.DecodeString(secret.Data["ca.crt"])
				if tokenErr == nil && authorityErr == nil {
					return map[string]any{"token": string(token), "ca": string(authority),
						"server": fmt.Sprintf("https://127.0.0.1:%d", kubeAPIPort)}, nil
				}
			}
			time.Sleep(500 * time.Millisecond)
		}
		return nil, fmt.Errorf("jeton du compte de service absent")
	}})
	register(Command{Name: "kube status", Usage: "kube status", Run: func([]string) (any, error) {
		if !kubeEnabled() {
			return map[string]any{"enabled": false}, nil
		}
		if _, err := os.Stat(kubeconfigPath); err != nil {
			return map[string]any{"enabled": true, "ready": false, "phase": "démarrage"}, nil
		}
		output, err := kubectl("get", "nodes", "-o", "json")
		if err != nil {
			return map[string]any{"enabled": true, "ready": false, "phase": "démarrage"}, nil
		}
		var nodes struct {
			Items []struct {
				Status struct {
					Conditions []struct{ Type, Status string }
					NodeInfo    struct {
						KubeletVersion string `json:"kubeletVersion"`
					} `json:"nodeInfo"`
				}
			}
		}
		if err := json.Unmarshal(output, &nodes); err != nil || len(nodes.Items) == 0 {
			return map[string]any{"enabled": true, "ready": false, "phase": "démarrage"}, nil
		}
		ready := false
		for _, condition := range nodes.Items[0].Status.Conditions {
			if condition.Type == "Ready" && condition.Status == "True" {
				ready = true
			}
		}
		return map[string]any{"enabled": true, "ready": ready, "version": nodes.Items[0].Status.NodeInfo.KubeletVersion,
			"apiPort": kubeAPIPort}, nil
	}})
	register(Command{Name: "kube config", Usage: "kube config", Run: func([]string) (any, error) {
		data, err := os.ReadFile(kubeconfigPath)
		if err != nil {
			return nil, fmt.Errorf("Kubernetes n'est pas prêt (%v)", err)
		}
		return map[string]any{"kubeconfig": string(data)}, nil
	}})
	register(Command{Name: "kube ports", Usage: "kube ports", Run: func([]string) (any, error) {
		if !kubeEnabled() {
			return []int{}, nil
		}
		ports := []int{kubeAPIPort}
		if output, err := kubectl("get", "services", "--all-namespaces", "-o", "json"); err == nil {
			ports = append(ports, loadBalancerPorts(output)...)
		}
		ports = uniqueSorted(ports)
		lines := make([]string, len(ports))
		for i, port := range ports {
			lines[i] = strconv.Itoa(port)
		}
		temporary := kubePortsFile + ".tmp"
		if os.WriteFile(temporary, []byte(strings.Join(lines, "\n")+"\n"), 0o644) == nil {
			os.Rename(temporary, kubePortsFile)
		}
		return ports, nil
	}})
}

// loadBalancerPorts : ports TCP des services LoadBalancer (servis sur l'adresse du nœud).
func loadBalancerPorts(output []byte) []int {
	var services struct {
		Items []struct {
			Spec struct {
				Type  string
				Ports []struct {
					Port     int
					Protocol string
				}
			}
		}
	}
	if json.Unmarshal(output, &services) != nil {
		return nil
	}
	var ports []int
	for _, service := range services.Items {
		if service.Spec.Type != "LoadBalancer" {
			continue
		}
		for _, port := range service.Spec.Ports {
			if (port.Protocol == "" || port.Protocol == "TCP") && port.Port > 0 && port.Port < 65536 {
				ports = append(ports, port.Port)
			}
		}
	}
	return ports
}

func uniqueSorted(values []int) []int {
	seen := map[int]bool{}
	var result []int
	for _, value := range values {
		if !seen[value] {
			seen[value] = true
			result = append(result, value)
		}
	}
	sort.Ints(result)
	return result
}
