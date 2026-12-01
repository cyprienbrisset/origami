package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fakeBtrfs simule btrfs sur un dossier temporaire : un sous-volume est un dossier, un
// instantané une copie, et chaque appel est noté.
type fakeBtrfs struct {
	calls [][]string
}

func (f *fakeBtrfs) Run(name string, args ...string) ([]byte, error) {
	f.calls = append(f.calls, append([]string{name}, args...))
	switch {
	case len(args) == 3 && args[0] == "subvolume" && args[1] == "create":
		return nil, os.Mkdir(args[2], 0o755)
	case len(args) >= 4 && args[0] == "subvolume" && args[1] == "snapshot":
		source, destination := args[len(args)-2], args[len(args)-1]
		if err := os.Mkdir(destination, 0o755); err != nil {
			return nil, err
		}
		entries, _ := os.ReadDir(source)
		for _, entry := range entries {
			data, _ := os.ReadFile(filepath.Join(source, entry.Name()))
			os.WriteFile(filepath.Join(destination, entry.Name()), data, 0o644)
		}
		return nil, nil
	case len(args) == 3 && args[0] == "subvolume" && args[1] == "delete":
		return nil, os.RemoveAll(args[2])
	case len(args) == 5 && args[0] == "filesystem" && args[1] == "du":
		return []byte("     Total   Exclusive  Set shared  Filename\n  1048576       4096     1044480  " + args[4] + "\n"), nil
	}
	return nil, errors.New("appel inattendu")
}

func setup(t *testing.T) (*fakeBtrfs, string) {
	t.Helper()
	root := t.TempDir()
	*volumesRoot = root
	volumesFilesystemOK = func(string) bool { return true }
	fake := &fakeBtrfs{}
	runner = fake
	return fake, root
}

func call(t *testing.T, line string) Response {
	t.Helper()
	response := dispatch(line)
	// Aller-retour JSON, comme sur le fil.
	data, _ := json.Marshal(response)
	var decoded Response
	json.Unmarshal(data, &decoded)
	return decoded
}

func TestCreateSnapshotUsageDelete(t *testing.T) {
	fake, root := setup(t)
	if r := call(t, "subvolume create origami-shop-main-pgdata"); !r.OK {
		t.Fatalf("création : %s", r.Error)
	}
	os.WriteFile(filepath.Join(root, "origami-shop-main-pgdata", "PG_VERSION"), []byte("17"), 0o644)
	if r := call(t, "subvolume snapshot origami-shop-main-pgdata origami-shop-feature-pgdata"); !r.OK {
		t.Fatalf("instantané : %s", r.Error)
	}
	if data, _ := os.ReadFile(filepath.Join(root, "origami-shop-feature-pgdata", "PG_VERSION")); string(data) != "17" {
		t.Fatal("l'instantané doit reprendre les données")
	}
	r := call(t, "subvolume snapshot origami-shop-main-pgdata imprint-1 readonly")
	if !r.OK || !contains(fake.calls[len(fake.calls)-1], "-r") {
		t.Fatalf("instantané en lecture seule : %v %v", r, fake.calls)
	}
	r = call(t, "subvolume usage origami-shop-feature-pgdata")
	usage := r.Result.(map[string]any)
	if !r.OK || usage["exclusive"].(float64) != 4096 || usage["shared"].(float64) != 1044480 {
		t.Fatalf("usage : %v", r)
	}
	r = call(t, "subvolume list")
	if names := r.Result.(map[string]any)["names"].([]any); len(names) != 3 {
		t.Fatalf("liste : %v", r)
	}
	if r := call(t, "subvolume delete origami-shop-feature-pgdata"); !r.OK {
		t.Fatalf("suppression : %s", r.Error)
	}
	if _, err := os.Stat(filepath.Join(root, "origami-shop-feature-pgdata")); err == nil {
		t.Fatal("le sous-volume doit être supprimé")
	}
}

func TestNamesAreConfined(t *testing.T) {
	fake, root := setup(t)
	os.Symlink("/etc", filepath.Join(root, "lien"))
	for _, line := range []string{
		"subvolume create ..",
		"subvolume create .cache",
		"subvolume create Majuscule",
		"subvolume create a/b",
		"subvolume create " + strings.Repeat("a", 129),
		"subvolume delete lien",
		"subvolume snapshot lien copie",
		"subvolume create a;reboot",
		"subvolume create $(reboot)",
		"subvolume  create a",
		"subvolume snapshot a b rw",
	} {
		if r := call(t, line); r.OK {
			t.Errorf("requête acceptée à tort : %q", line)
		}
	}
	if len(fake.calls) != 0 {
		t.Fatalf("btrfs ne doit pas être appelé : %v", fake.calls)
	}
}

func TestRefusesWhenNotBtrfs(t *testing.T) {
	_, _ = setup(t)
	volumesFilesystemOK = func(string) bool { return false }
	if r := call(t, "subvolume create a"); r.OK || !strings.Contains(r.Error, "btrfs") {
		t.Fatalf("doit refuser hors btrfs : %v", r)
	}
	r := call(t, "hello")
	facts := r.Result.(map[string]any)["facts"].(map[string]any)["volumes"].(map[string]any)
	if facts["ready"] != false {
		t.Fatalf("hello doit signaler le disque non prêt : %v", r)
	}
}

func TestExistingDestinationRefused(t *testing.T) {
	_, _ = setup(t)
	call(t, "subvolume create a")
	call(t, "subvolume create b")
	if r := call(t, "subvolume snapshot a b"); r.OK {
		t.Fatal("un instantané ne doit jamais écraser un sous-volume")
	}
	if r := call(t, "subvolume create a"); r.OK {
		t.Fatal("création en double")
	}
}

func TestProtocolSession(t *testing.T) {
	_, _ = setup(t)
	var out bytes.Buffer
	in := strings.NewReader("hello\nsubvolume create a\ninconnu\n")
	serve(session{in, &out})
	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 3 {
		t.Fatalf("une réponse par ligne attendue : %q", out.String())
	}
	var hello Response
	json.Unmarshal([]byte(lines[0]), &hello)
	commands := hello.Result.(map[string]any)["commands"].([]any)
	if !hello.OK || !containsAny(commands, "subvolume snapshot") {
		t.Fatalf("hello : %s", lines[0])
	}
	if !strings.Contains(lines[2], `"ok":false`) {
		t.Fatalf("commande inconnue : %s", lines[2])
	}
}

func TestLongLineClosesSession(t *testing.T) {
	var out bytes.Buffer
	serve(session{strings.NewReader(strings.Repeat("a", 5000) + "\nhello\n"), &out})
	if strings.Count(out.String(), "\n") != 1 || !strings.Contains(out.String(), "trop longue") {
		t.Fatalf("une ligne trop longue doit clore la session : %q", out.String())
	}
}

func TestParseDu(t *testing.T) {
	total, exclusive, shared, err := parseDu("     Total   Exclusive  Set shared  Filename\n   16384       16384           -  /v/a\n")
	if err != nil || total != 16384 || exclusive != 16384 || shared != 0 {
		t.Fatalf("%d %d %d %v", total, exclusive, shared, err)
	}
}

func contains(values []string, wanted string) bool {
	for _, value := range values {
		if value == wanted {
			return true
		}
	}
	return false
}

func containsAny(values []any, wanted string) bool {
	for _, value := range values {
		if value == wanted {
			return true
		}
	}
	return false
}

// session : entrée et sortie séparées, comme une connexion.
type session struct {
	in  *strings.Reader
	out *bytes.Buffer
}

func (s session) Read(p []byte) (int, error)  { return s.in.Read(p) }
func (s session) Write(p []byte) (int, error) { return s.out.Write(p) }
