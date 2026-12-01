package main

// Famille « subvolume » : volumes copie-à-l'écriture d'Origami (PRD §23.2, D1).
//
// Chaque volume d'Origami est un sous-volume btrfs placé directement sous le point de montage du
// second disque (/var/lib/origami/volumes). Brancher une base, c'est en faire un instantané :
// création en temps constant, et seuls les blocs modifiés ensuite occupent le disque.
//
// Tout nom reçu est validé (validName) et le chemin obtenu doit rester un enfant direct du point
// de montage : ni « / », ni « .. », ni lien symbolique.

import (
	"errors"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

var (
	volumesRoot = flag.String("volumes", "/var/lib/origami/volumes", "point de montage btrfs des volumes")
	btrfsBinary = flag.String("btrfs", "/sbin/btrfs", "programme btrfs")
)

// volumesFilesystemOK : le point de montage est-il bien un système btrfs ? Remplacé dans les tests.
var volumesFilesystemOK = isBtrfs

func init() {
	register(Command{Name: "subvolume create", Usage: "subvolume create <nom>", MinArgs: 1, MaxArgs: 1, Run: subvolumeCreate})
	register(Command{Name: "subvolume snapshot", Usage: "subvolume snapshot <source> <destination> [readonly]", MinArgs: 2, MaxArgs: 3, Run: subvolumeSnapshot})
	register(Command{Name: "subvolume delete", Usage: "subvolume delete <nom>", MinArgs: 1, MaxArgs: 1, Run: subvolumeDelete})
	register(Command{Name: "subvolume usage", Usage: "subvolume usage <nom>", MinArgs: 1, MaxArgs: 1, Run: subvolumeUsage})
	register(Command{Name: "subvolume list", Usage: "subvolume list", Run: subvolumeList})
	registerFact("volumes", func() any {
		return map[string]any{"root": volumesRootPath(), "ready": volumesReady() == nil}
	})
}

func volumesRootPath() string {
	return filepath.Clean(*volumesRoot)
}

// volumesReady vérifie le point de montage : dossier réel (pas un lien) sur btrfs.
func volumesReady() error {
	root := volumesRootPath()
	info, err := os.Lstat(root)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return errors.New("disque des volumes absent")
	}
	if !volumesFilesystemOK(root) {
		return errors.New("le disque des volumes n'est pas en btrfs")
	}
	return nil
}

// subvolumePath : chemin d'un sous-volume, confiné au point de montage.
func subvolumePath(name string) (string, error) {
	if !validName(name) {
		return "", fmt.Errorf("nom de sous-volume invalide")
	}
	root := volumesRootPath()
	path := filepath.Join(root, name)
	if filepath.Dir(path) != root {
		return "", fmt.Errorf("nom de sous-volume invalide")
	}
	return path, nil
}

// existing : chemin d'un sous-volume qui doit exister (dossier réel).
func existing(name string) (string, error) {
	path, err := subvolumePath(name)
	if err != nil {
		return "", err
	}
	info, err := os.Lstat(path)
	if err != nil {
		return "", fmt.Errorf("sous-volume %s introuvable", name)
	}
	if !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return "", fmt.Errorf("%s n'est pas un sous-volume", name)
	}
	return path, nil
}

// absent : chemin d'un sous-volume à créer (rien ne doit exister à cet endroit).
func absent(name string) (string, error) {
	path, err := subvolumePath(name)
	if err != nil {
		return "", err
	}
	if _, err := os.Lstat(path); err == nil {
		return "", fmt.Errorf("sous-volume %s déjà présent", name)
	}
	return path, nil
}

func subvolumeCreate(args []string) (any, error) {
	if err := volumesReady(); err != nil {
		return nil, err
	}
	path, err := absent(args[0])
	if err != nil {
		return nil, err
	}
	if _, err := runner.Run(*btrfsBinary, "subvolume", "create", path); err != nil {
		return nil, err
	}
	return map[string]any{"name": args[0], "path": path}, nil
}

func subvolumeSnapshot(args []string) (any, error) {
	if err := volumesReady(); err != nil {
		return nil, err
	}
	readonly := false
	if len(args) == 3 {
		if args[2] != "readonly" {
			return nil, errors.New("usage : subvolume snapshot <source> <destination> [readonly]")
		}
		readonly = true
	}
	source, err := existing(args[0])
	if err != nil {
		return nil, err
	}
	destination, err := absent(args[1])
	if err != nil {
		return nil, err
	}
	command := []string{"subvolume", "snapshot"}
	if readonly {
		command = append(command, "-r")
	}
	if _, err := runner.Run(*btrfsBinary, append(command, source, destination)...); err != nil {
		return nil, err
	}
	return map[string]any{"name": args[1], "path": destination, "readonly": readonly}, nil
}

func subvolumeDelete(args []string) (any, error) {
	if err := volumesReady(); err != nil {
		return nil, err
	}
	path, err := existing(args[0])
	if err != nil {
		return nil, err
	}
	if _, err := runner.Run(*btrfsBinary, "subvolume", "delete", path); err != nil {
		return nil, err
	}
	return map[string]any{"name": args[0]}, nil
}

// subvolumeUsage : octets du sous-volume, dont exclusifs (ce que coûte la branche) et partagés
// (blocs encore communs avec sa source ou d'autres instantanés), d'après `btrfs filesystem du`.
func subvolumeUsage(args []string) (any, error) {
	if err := volumesReady(); err != nil {
		return nil, err
	}
	path, err := existing(args[0])
	if err != nil {
		return nil, err
	}
	out, err := runner.Run(*btrfsBinary, "filesystem", "du", "-s", "--raw", path)
	if err != nil {
		return nil, err
	}
	total, exclusive, shared, err := parseDu(string(out))
	if err != nil {
		return nil, err
	}
	return map[string]any{"name": args[0], "total": total, "exclusive": exclusive, "shared": shared}, nil
}

// parseDu lit la dernière ligne de `btrfs filesystem du -s --raw` : total, exclusif, partagé, chemin.
func parseDu(output string) (total, exclusive, shared int64, err error) {
	lines := strings.Split(strings.TrimSpace(output), "\n")
	fields := strings.Fields(lines[len(lines)-1])
	if len(fields) < 3 {
		return 0, 0, 0, errors.New("sortie de btrfs filesystem du illisible")
	}
	values := make([]int64, 3)
	for i := range values {
		if values[i], err = strconv.ParseInt(fields[i], 10, 64); err != nil {
			// « Set shared » peut valoir « - » quand rien n'est partagé.
			if fields[i] == "-" {
				values[i], err = 0, nil
				continue
			}
			return 0, 0, 0, errors.New("sortie de btrfs filesystem du illisible")
		}
	}
	return values[0], values[1], values[2], nil
}

func subvolumeList([]string) (any, error) {
	if err := volumesReady(); err != nil {
		return nil, err
	}
	entries, err := os.ReadDir(volumesRootPath())
	if err != nil {
		return nil, err
	}
	names := []string{}
	for _, entry := range entries {
		if entry.IsDir() && validName(entry.Name()) {
			names = append(names, entry.Name())
		}
	}
	sort.Strings(names)
	return map[string]any{"names": names}, nil
}
