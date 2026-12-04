package main

// Couches d'images de Docker : un fichier identique dans plusieurs couches (le même paquet npm dans
// vingt images de services, la même bibliothèque dans l'image de chaque branche) devient un seul
// inode, par des liens durs. Une seule copie sur le disque de la VM, et surtout une seule en mémoire :
// le cache de pages de Linux est propre à chaque inode, et les conteneurs qui lisent ce fichier,
// quelle que soit leur image, partagent désormais ses pages.
//
// Règles de sûreté :
//   - seules les couches d'images (layerdb/sha256/*/cache-id), jamais la couche inscriptible d'un
//     conteneur ;
//   - une couche montée par un conteneur en marche n'est jamais modifiée (overlayfs interdit de
//     changer ses couches basses sous un montage actif) ; elle peut servir de modèle ;
//   - deux fichiers ne sont liés que s'ils ont le même contenu (SHA-256), la même taille, le même
//     mode, le même propriétaire, et aucun attribut étendu (capacités, marques d'overlayfs) ;
//   - le remplacement est atomique : lien vers un nom temporaire, puis renommage par-dessus.
// Le contenu de chaque couche est inchangé ; Docker reconstitue l'archive d'une couche (push, save)
// à partir des en-têtes qu'il a gardés (tar-split), son empreinte ne change pas.

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

var (
	dockerRoot   = "/var/lib/docker"
	mountsPath   = "/proc/self/mounts"
	dedupeIndex  = "/var/lib/origami/layer-dedupe.json"
	dedupeMinLen = int64(16 << 10)
)

func init() {
	register(Command{Name: "layers dedupe", Usage: "layers dedupe", Run: func([]string) (any, error) {
		return dedupeLayers(dockerRoot)
	}})
}

// dedupeResult : fichiers remplacés par un lien, octets ainsi partagés, couches laissées de côté.
type dedupeResult struct {
	Linked  int   `json:"linked"`
	Bytes   int64 `json:"bytes"`
	Layers  int   `json:"layers"`
	Skipped int   `json:"skipped"`
	Hashed  int   `json:"hashed"`
}

type candidate struct {
	path       string
	size       int64
	mode       uint32
	uid, gid   uint32
	inode, dev uint64
	mtime      int64
	writable   bool // couche non montée : peut être remplacé
}

// Empreintes déjà calculées : chemin → taille, date et inode au moment du calcul.
type indexEntry struct {
	Size  int64  `json:"s"`
	Mtime int64  `json:"m"`
	Inode uint64 `json:"i"`
	Hash  string `json:"h"`
}

func dedupeLayers(root string) (dedupeResult, error) {
	var result dedupeResult
	layers, err := imageLayers(root)
	if err != nil {
		return result, err
	}
	busy := mountedLayers(root)
	result.Layers = len(layers)
	index := map[string]indexEntry{}
	if data, err := os.ReadFile(dedupeIndex); err == nil {
		_ = json.Unmarshal(data, &index)
	}
	type groupKey struct {
		size     int64
		mode     uint32
		uid, gid uint32
		dev      uint64
	}
	groups := map[groupKey][]candidate{}
	for _, layer := range layers {
		writable := !busy[layer]
		if !writable {
			result.Skipped++
		}
		diff := filepath.Join(root, "overlay2", layer, "diff")
		_ = filepath.WalkDir(diff, func(path string, entry fs.DirEntry, err error) error {
			if err != nil || !entry.Type().IsRegular() {
				return nil
			}
			c, ok := statFile(path)
			if !ok || c.size < dedupeMinLen || hasXattrs(path) {
				return nil
			}
			c.writable = writable
			key := groupKey{c.size, c.mode, c.uid, c.gid, c.dev}
			groups[key] = append(groups[key], c)
			return nil
		})
	}
	fresh := map[string]indexEntry{}
	hash := func(c candidate) string {
		if entry, ok := index[c.path]; ok && entry.Size == c.size && entry.Mtime == c.mtime && entry.Inode == c.inode {
			fresh[c.path] = entry
			return entry.Hash
		}
		file, err := os.Open(c.path)
		if err != nil {
			return ""
		}
		defer file.Close()
		digest := sha256.New()
		if _, err := io.Copy(digest, bufio.NewReaderSize(file, 1<<20)); err != nil {
			return ""
		}
		result.Hashed++
		sum := hex.EncodeToString(digest.Sum(nil))
		fresh[c.path] = indexEntry{c.size, c.mtime, c.inode, sum}
		return sum
	}
	for _, members := range groups {
		inodes := map[uint64]bool{}
		for _, c := range members {
			inodes[c.inode] = true
		}
		if len(inodes) < 2 {
			continue // un seul contenu physique : rien à partager
		}
		byHash := map[string][]candidate{}
		for _, c := range members {
			if sum := hash(c); sum != "" {
				byHash[sum] = append(byHash[sum], c)
			}
		}
		for _, same := range byHash {
			// Modèle : l'inode le plus partagé déjà (stable d'un passage à l'autre), à défaut le premier chemin.
			sort.Slice(same, func(i, j int) bool { return same[i].path < same[j].path })
			counts := map[uint64]int{}
			for _, c := range same {
				counts[c.inode]++
			}
			model := same[0]
			for _, c := range same {
				if counts[c.inode] > counts[model.inode] {
					model = c
				}
			}
			for _, c := range same {
				if c.inode == model.inode || !c.writable {
					continue
				}
				if replaceWithLink(model.path, c.path) == nil {
					result.Linked++
					result.Bytes += c.size
					delete(fresh, c.path)
				}
			}
		}
	}
	if data, err := json.Marshal(fresh); err == nil {
		_ = os.WriteFile(dedupeIndex+".tmp", data, 0o600)
		_ = os.Rename(dedupeIndex+".tmp", dedupeIndex)
	}
	return result, nil
}

// imageLayers : identifiants des dossiers overlay2 des couches d'images.
func imageLayers(root string) ([]string, error) {
	paths, err := filepath.Glob(filepath.Join(root, "image", "overlay2", "layerdb", "sha256", "*", "cache-id"))
	if err != nil {
		return nil, err
	}
	var layers []string
	for _, path := range paths {
		data, err := os.ReadFile(path)
		id := strings.TrimSpace(string(data))
		if err != nil || id == "" || strings.ContainsAny(id, "/.") {
			continue
		}
		layers = append(layers, id)
	}
	sort.Strings(layers)
	return layers, nil
}

// mountedLayers : couches qui apparaissent dans un montage overlay en cours (lowerdir, upperdir).
func mountedLayers(root string) map[string]bool {
	busy := map[string]bool{}
	data, err := os.ReadFile(mountsPath)
	if err != nil {
		return busy
	}
	// Racine telle quelle et résolue : un chemin de montage peut être l'une ou l'autre.
	overlay := filepath.Join(root, "overlay2") + "/"
	prefixes := []string{overlay}
	if resolved, err := filepath.EvalSymlinks(overlay); err == nil {
		prefixes = append(prefixes, resolved+"/")
	}
	for _, line := range strings.Split(string(data), "\n") {
		fields := strings.Fields(line)
		if len(fields) < 4 || fields[2] != "overlay" {
			continue
		}
		for _, option := range strings.Split(fields[3], ",") {
			key, value, found := strings.Cut(option, "=")
			if !found || (key != "lowerdir" && key != "upperdir") {
				continue
			}
			for _, dir := range strings.Split(value, ":") {
				// Raccourcis overlay2/l/<lien> → ../<couche>/diff.
				if !filepath.IsAbs(dir) {
					dir = filepath.Join(overlay, dir)
				}
				if resolved, err := filepath.EvalSymlinks(dir); err == nil {
					dir = resolved
				}
				for _, prefix := range prefixes {
					if rest, ok := strings.CutPrefix(dir, prefix); ok {
						busy[strings.SplitN(rest, "/", 2)[0]] = true
					}
				}
			}
		}
	}
	return busy
}

// replaceWithLink remplace `path` par un lien dur vers `model`, atomiquement.
func replaceWithLink(model, path string) error {
	temporary := fmt.Sprintf("%s.origami-%d", path, os.Getpid())
	if err := os.Link(model, temporary); err != nil {
		return err
	}
	if err := os.Rename(temporary, path); err != nil {
		_ = os.Remove(temporary)
		return err
	}
	return nil
}
