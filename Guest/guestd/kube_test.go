package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestKubePortsListsLoadBalancersAndTheAPI(t *testing.T) {
	directory := t.TempDir()
	savedCmdline, savedPorts, savedRunner := cmdlinePath, kubePortsFile, runner
	t.Cleanup(func() { cmdlinePath, kubePortsFile, runner = savedCmdline, savedPorts, savedRunner })
	cmdlinePath = filepath.Join(directory, "cmdline")
	kubePortsFile = filepath.Join(directory, "kube-ports")
	os.WriteFile(cmdlinePath, []byte("console=hvc0 origami.k8s=1 psi=1\n"), 0o644)
	runner = scripted{`{"items":[
		{"spec":{"type":"ClusterIP","ports":[{"port":80}]}},
		{"spec":{"type":"LoadBalancer","ports":[{"port":8080,"protocol":"TCP"},{"port":53,"protocol":"UDP"}]}},
		{"spec":{"type":"LoadBalancer","ports":[{"port":8080}]}}]}`}
	response := call(t, "kube ports")
	ports, _ := response.Result.([]any)
	if !response.OK || len(ports) != 2 || ports[0] != float64(8080) || ports[1] != float64(kubeAPIPort) {
		t.Fatalf("kube ports : %+v", response)
	}
	if data, _ := os.ReadFile(kubePortsFile); string(data) != "8080\n26443\n" {
		t.Fatalf("fichier des ports : %q", data)
	}
	// Kubernetes désactivé : aucun port, et l'état le dit.
	os.WriteFile(cmdlinePath, []byte("console=hvc0 psi=1\n"), 0o644)
	if status := call(t, "kube status"); !status.OK || status.Result.(map[string]any)["enabled"] != false {
		t.Fatalf("kube status : %+v", status)
	}
}

type scripted struct{ output string }

func (s scripted) Run(string, ...string) ([]byte, error) { return []byte(s.output), nil }
