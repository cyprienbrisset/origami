package main

// Disques de la VM : place libre, et restitution au Mac des blocs libérés (TRIM). Les images
// disque sont creuses : sans TRIM, un bloc écrit une fois reste pris sur le Mac même après
// un `docker rmi`. Seuls les deux points de montage d'Origami sont concernés ; l'hôte ne
// fournit aucun chemin.

import "fmt"

// Point de montage de chaque disque, par nom rendu à l'hôte.
var diskMounts = []struct{ name, path string }{
	{"data", "/var/lib/origami"},
	{"volumes", "/var/lib/origami/volumes"},
}

// Opérations système (disk_linux.go) ; remplaçables dans les tests.
var (
	diskSpace = filesystemSpace
	diskTrim  = trimFilesystem
	// diskMounted : le chemin est la racine d'un système de fichiers monté (pas un simple dossier
	// de la surcouche en mémoire).
	diskMounted = isMountPoint
)

func init() {
	register(Command{Name: "disk stat", Usage: "disk stat", Run: func([]string) (any, error) {
		result := map[string]any{}
		for _, mount := range diskMounts {
			if !diskMounted(mount.path) {
				continue
			}
			size, free, err := diskSpace(mount.path)
			if err != nil {
				return nil, fmt.Errorf("%s : %v", mount.name, err)
			}
			result[mount.name] = map[string]any{"size": size, "free": free}
		}
		return result, nil
	}})
	register(Command{Name: "disk trim", Usage: "disk trim", Run: func([]string) (any, error) {
		result := map[string]any{}
		for _, mount := range diskMounts {
			if !diskMounted(mount.path) {
				continue
			}
			trimmed, err := diskTrim(mount.path)
			if err != nil {
				return nil, fmt.Errorf("%s : %v", mount.name, err)
			}
			result[mount.name] = trimmed
		}
		return result, nil
	}})
}
