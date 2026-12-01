package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestBundleDetection(t *testing.T) {
	if b, ok := bundleFor([]string{"--root", "/run/runc", "create", "--bundle", "/b/1", "id"}); !ok || b != "/b/1" {
		t.Fatalf("bundle non détecté : %q %v", b, ok)
	}
	if _, ok := bundleFor([]string{"start", "id"}); ok {
		t.Fatal("start ne doit pas modifier le bundle")
	}
}

func TestInjectionKeepsUserSettings(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "config.json")
	os.WriteFile(path, []byte(`{"ociVersion":"1.2.0","process":{"args":["python"],"env":["PATH=/usr/bin"]},"root":{"path":"rootfs"}}`), 0o600)
	if err := injectEnvironment(path); err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(path)
	if !strings.Contains(string(data), "PYTHONHASHSEED=0") || !strings.Contains(string(data), `"root":{"path":"rootfs"}`) {
		t.Fatalf("injection incorrecte : %s", data)
	}

	os.WriteFile(path, []byte(`{"process":{"env":["PYTHONHASHSEED=random"]}}`), 0o600)
	injectEnvironment(path)
	data, _ = os.ReadFile(path)
	if strings.Contains(string(data), "PYTHONHASHSEED=0") {
		t.Fatal("un réglage défini par le conteneur ne doit pas être remplacé")
	}
}
