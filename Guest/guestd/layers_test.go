package main

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

func layerFixture(t *testing.T, files map[string]string, mounts string) string {
	t.Helper()
	root := t.TempDir()
	for layer := range map[string]bool{"one": true, "two": true, "busy": true} {
		db := filepath.Join(root, "image", "overlay2", "layerdb", "sha256", "id-"+layer)
		if err := os.MkdirAll(db, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(db, "cache-id"), []byte(layer), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for path, content := range files {
		full := filepath.Join(root, "overlay2", path)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	mountsPath = filepath.Join(root, "mounts")
	dedupeIndex = filepath.Join(root, "index.json")
	if err := os.WriteFile(mountsPath, []byte(strings.ReplaceAll(mounts, "ROOT", root)), 0o644); err != nil {
		t.Fatal(err)
	}
	return root
}

func inode(t *testing.T, path string) uint64 {
	t.Helper()
	var stat syscall.Stat_t
	if err := syscall.Stat(path, &stat); err != nil {
		t.Fatal(err)
	}
	return uint64(stat.Ino)
}

func TestIdenticalFilesAcrossLayersShareOneInode(t *testing.T) {
	big := strings.Repeat("a", 20<<10)
	other := strings.Repeat("b", 20<<10)
	root := layerFixture(t, map[string]string{
		"one/diff/app/node_modules/react/index.js":  big,
		"two/diff/app/node_modules/react/index.js":  big,
		"two/diff/app/node_modules/other/index.js":  other,
		"busy/diff/app/node_modules/react/index.js": big,
		"one/diff/small.txt":                        "x",
		"two/diff/small.txt":                        "x",
	}, "overlay /merged overlay rw,lowerdir=ROOT/overlay2/busy/diff,upperdir=ROOT/overlay2/c/diff 0 0\n")
	result, err := dedupeLayers(root)
	if err != nil {
		t.Fatal(err)
	}
	o := filepath.Join(root, "overlay2")
	busy := inode(t, o+"/busy/diff/app/node_modules/react/index.js")
	if inode(t, o+"/one/diff/app/node_modules/react/index.js") != inode(t, o+"/two/diff/app/node_modules/react/index.js") {
		t.Fatal("contenu identique : un seul inode attendu")
	}
	if inode(t, o+"/one/diff/app/node_modules/react/index.js") == busy {
		// Le modèle peut être n'importe lequel, mais la couche montée garde son propre fichier
		// seulement si elle n'a pas été choisie : elle ne doit jamais être remplacée.
		t.Log("modèle pris dans la couche montée")
	}
	if inode(t, o+"/two/diff/app/node_modules/other/index.js") == inode(t, o+"/two/diff/app/node_modules/react/index.js") {
		t.Fatal("contenus différents liés")
	}
	if inode(t, o+"/one/diff/small.txt") == inode(t, o+"/two/diff/small.txt") {
		t.Fatal("petit fichier lié")
	}
	if result.Skipped != 1 || result.Linked < 1 || result.Bytes < int64(len(big)) {
		t.Fatalf("bilan inattendu : %+v", result)
	}
	if data, _ := os.ReadFile(o + "/two/diff/app/node_modules/react/index.js"); string(data) != big {
		t.Fatal("contenu modifié")
	}
	// Second passage : rien de plus à lier, et les empreintes viennent de l'index.
	again, err := dedupeLayers(root)
	if err != nil || again.Linked != 0 {
		t.Fatalf("second passage : %+v, %v", again, err)
	}
}

func TestMountedLayersAreFoundThroughShortLinks(t *testing.T) {
	root := layerFixture(t, map[string]string{"busy/diff/f": "x"}, "")
	if err := os.MkdirAll(filepath.Join(root, "overlay2", "l"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("../busy/diff", filepath.Join(root, "overlay2", "l", "ABC")); err != nil {
		t.Fatal(err)
	}
	mounts := "overlay /m overlay rw,lowerdir=" + root + "/overlay2/l/ABC,upperdir=" + root + "/overlay2/c/diff 0 0\n"
	if err := os.WriteFile(mountsPath, []byte(mounts), 0o644); err != nil {
		t.Fatal(err)
	}
	if busy := mountedLayers(root); !busy["busy"] || !busy["c"] {
		t.Fatalf("couches montées : %v", busy)
	}
}
