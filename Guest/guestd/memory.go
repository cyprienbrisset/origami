// Famille « memory » (et « zram ») : mémoire des conteneurs par cgroup v2, pour le pliage
// profond (PRD §23.3) : réclamation vers zram (M1), memory.high par paliers (M2), pression
// (PSI) et composition de la mémoire (M6).
//
// Un conteneur est désigné par son identifiant Docker complet (64 caractères hexadécimaux),
// jamais par un chemin : l'agent retrouve lui-même son cgroup sous /sys/fs/cgroup.
package main

import (
	"bufio"
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
)

// Racines du système, remplacées par un faux /sys dans les tests.
var (
	cgroupRoot = "/sys/fs/cgroup"
	procRoot   = "/proc"
	zramRoot   = "/sys/block/zram0"
)

var containerIDPattern = regexp.MustCompile(`^[0-9a-f]{64}$`)

// Bornes de sécurité : jamais de memory.high minuscule (le conteneur se figerait en réclamation).
const (
	minMemoryHigh = 8 << 20
	maxReclaim    = 64 << 30
)

func init() {
	register(Command{Name: "memory reclaim", Usage: "memory reclaim <id> <octets>", MinArgs: 2, MaxArgs: 2, Run: memoryReclaim})
	register(Command{Name: "memory high", Usage: "memory high <id> <octets|max>", MinArgs: 2, MaxArgs: 2, Run: memoryHigh})
	register(Command{Name: "memory stat", Usage: "memory stat <id>", MinArgs: 1, MaxArgs: 1, Run: memoryStat})
	register(Command{Name: "memory psi", Usage: "memory psi <id>", MinArgs: 1, MaxArgs: 1, Run: memoryPSI})
	register(Command{Name: "zram stat", Usage: "zram stat", Run: zramStat})
	registerFact("zram", func() any {
		_, err := os.Stat(filepath.Join(zramRoot, "disksize"))
		return err == nil
	})
}

// containerCgroup retrouve le dossier cgroup v2 d'un conteneur Docker à partir de son identifiant.
// Emplacements usuels d'abord (pilote cgroupfs, puis systemd), sinon /proc/<pid>/cgroup.
func containerCgroup(id string) (string, error) {
	if !containerIDPattern.MatchString(id) {
		return "", errors.New("identifiant de conteneur invalide (64 caractères hexadécimaux attendus)")
	}
	candidates := []string{
		filepath.Join(cgroupRoot, "docker", id),
		filepath.Join(cgroupRoot, "system.slice", "docker-"+id+".scope"),
		filepath.Join(cgroupRoot, "docker.slice", "docker-"+id+".scope"),
	}
	for _, path := range candidates {
		if info, err := os.Stat(path); err == nil && info.IsDir() {
			return path, nil
		}
	}
	if path, ok := cgroupFromProc(id); ok {
		return path, nil
	}
	return "", errors.New("cgroup du conteneur introuvable")
}

// cgroupFromProc parcourt /proc/<pid>/cgroup (ligne « 0::/chemin ») à la recherche du conteneur.
// Le chemin retenu doit rester sous la racine des cgroups et nommer le conteneur.
func cgroupFromProc(id string) (string, bool) {
	entries, err := os.ReadDir(procRoot)
	if err != nil {
		return "", false
	}
	for _, entry := range entries {
		if _, err := strconv.Atoi(entry.Name()); err != nil {
			continue
		}
		data, err := os.ReadFile(filepath.Join(procRoot, entry.Name(), "cgroup"))
		if err != nil {
			continue
		}
		for _, line := range strings.Split(string(data), "\n") {
			relative, ok := strings.CutPrefix(line, "0::")
			if !ok || !strings.Contains(filepath.Base(relative), id) {
				continue
			}
			// Clean("/"+…) neutralise les « .. » : le chemin reste sous la racine des cgroups.
			path := filepath.Join(cgroupRoot, filepath.Clean("/"+relative))
			if info, err := os.Stat(path); err == nil && info.IsDir() && strings.HasPrefix(path, cgroupRoot+"/") {
				return path, true
			}
		}
	}
	return "", false
}

// writeControl écrit une valeur dans un fichier de contrôle existant (jamais de création).
func writeControl(path, value string) error {
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_TRUNC, 0)
	if err != nil {
		return err
	}
	_, err = file.WriteString(value)
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	return err
}

func readInt(path string) (int64, bool) {
	data, err := os.ReadFile(path)
	if err != nil {
		return 0, false
	}
	text := strings.TrimSpace(string(data))
	if text == "max" {
		return -1, true
	}
	value, err := strconv.ParseInt(text, 10, 64)
	return value, err == nil
}

func parseBytes(text string) (int64, error) {
	value, err := strconv.ParseInt(text, 10, 64)
	if err != nil || value < 0 {
		return 0, errors.New("nombre d'octets invalide")
	}
	return value, nil
}

// keyValues lit un fichier « clé valeur » par ligne (memory.stat, cpu.stat).
func keyValues(path string) (map[string]int64, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	values := map[string]int64{}
	scanner := bufio.NewScanner(file)
	for scanner.Scan() {
		fields := strings.Fields(scanner.Text())
		if len(fields) != 2 {
			continue
		}
		if value, err := strconv.ParseInt(fields[1], 10, 64); err == nil {
			values[fields[0]] = value
		}
	}
	return values, scanner.Err()
}

// memoryReclaim : réclamation proactive (memory.reclaim). Fonctionne aussi sur un conteneur gelé ;
// sa mémoire anonyme part dans zram si le conteneur a droit au swap.
func memoryReclaim(args []string) (any, error) {
	path, err := containerCgroup(args[0])
	if err != nil {
		return nil, err
	}
	amount, err := parseBytes(args[1])
	if err != nil {
		return nil, err
	}
	if amount == 0 || amount > maxReclaim {
		return nil, errors.New("quantité à réclamer hors limites")
	}
	before, _ := readInt(filepath.Join(path, "memory.current"))
	err = writeControl(filepath.Join(path, "memory.reclaim"), strconv.FormatInt(amount, 10))
	// EAGAIN : le noyau n'a pas pu tout réclamer ; ce n'est pas une erreur pour l'appelant.
	complete := err == nil
	if err != nil && !errors.Is(err, syscall.EAGAIN) {
		return nil, err
	}
	after, _ := readInt(filepath.Join(path, "memory.current"))
	return map[string]any{"requested": amount, "complete": complete, "before": before, "after": after}, nil
}

// memoryHigh : plafond souple (memory.high) ; « max » le retire.
func memoryHigh(args []string) (any, error) {
	path, err := containerCgroup(args[0])
	if err != nil {
		return nil, err
	}
	value := args[1]
	if value != "max" {
		amount, err := parseBytes(value)
		if err != nil {
			return nil, err
		}
		if amount < minMemoryHigh {
			return nil, errors.New("memory.high trop bas (8 Mio au minimum)")
		}
		value = strconv.FormatInt(amount, 10)
	}
	if err := writeControl(filepath.Join(path, "memory.high"), value); err != nil {
		return nil, err
	}
	high, _ := readInt(filepath.Join(path, "memory.high"))
	return map[string]any{"high": high}, nil
}

// memoryStat : composition de la mémoire du conteneur. -1 signifie « max » (aucune limite).
func memoryStat(args []string) (any, error) {
	path, err := containerCgroup(args[0])
	if err != nil {
		return nil, err
	}
	stat, err := keyValues(filepath.Join(path, "memory.stat"))
	if err != nil {
		return nil, err
	}
	current, _ := readInt(filepath.Join(path, "memory.current"))
	high, _ := readInt(filepath.Join(path, "memory.high"))
	limit, _ := readInt(filepath.Join(path, "memory.max"))
	swap, _ := readInt(filepath.Join(path, "memory.swap.current"))
	swapMax, hasSwapMax := readInt(filepath.Join(path, "memory.swap.max"))
	if !hasSwapMax {
		swapMax = -1
	}
	// Ensemble de travail : comme cAdvisor et Docker, mémoire utilisée moins le cache inactif.
	working := current - stat["inactive_file"]
	if working < 0 {
		working = 0
	}
	return map[string]any{
		"current":      current,
		"high":         high,
		"max":          limit,
		"anon":         stat["anon"],
		"file":         stat["file"],
		"shmem":        stat["shmem"],
		"activeAnon":   stat["active_anon"],
		"inactiveAnon": stat["inactive_anon"],
		"activeFile":   stat["active_file"],
		"inactiveFile": stat["inactive_file"],
		"kernel":       stat["kernel"],
		"swap":         swap,
		"swapMax":      swapMax,
		"zswap":        stat["zswap"],
		"zswapped":     stat["zswapped"],
		"workingSet":   working,
		"frozen":       frozen(path),
		"ksmMerging":   ksmMergingPages(path),
	}, nil
}

// ksmMergingPages : pages des processus du conteneur fusionnées par KSM (/proc/<pid>/ksm_merging_pages),
// pour imputer à chaque branche la mémoire que la fusion lui fait économiser (M6).
func ksmMergingPages(path string) int64 {
	data, err := os.ReadFile(filepath.Join(path, "cgroup.procs"))
	if err != nil {
		return 0
	}
	var total int64
	for _, field := range strings.Fields(string(data)) {
		if _, err := strconv.Atoi(field); err != nil {
			continue
		}
		if pages, ok := readInt(filepath.Join(procRoot, field, "ksm_merging_pages")); ok && pages > 0 {
			total += pages
		}
	}
	return total
}

func frozen(path string) bool {
	data, err := os.ReadFile(filepath.Join(path, "cgroup.freeze"))
	return err == nil && strings.TrimSpace(string(data)) == "1"
}

// pressureLine : « some avg10=0.00 avg60=0.00 avg300=0.00 total=0 ».
type pressureLine struct {
	Avg10  float64 `json:"avg10"`
	Avg60  float64 `json:"avg60"`
	Avg300 float64 `json:"avg300"`
	Total  int64   `json:"total"`
}

func parsePressure(text string) map[string]pressureLine {
	result := map[string]pressureLine{}
	for _, line := range strings.Split(text, "\n") {
		fields := strings.Fields(line)
		if len(fields) < 5 || (fields[0] != "some" && fields[0] != "full") {
			continue
		}
		var entry pressureLine
		for _, field := range fields[1:] {
			key, value, _ := strings.Cut(field, "=")
			switch key {
			case "avg10":
				entry.Avg10, _ = strconv.ParseFloat(value, 64)
			case "avg60":
				entry.Avg60, _ = strconv.ParseFloat(value, 64)
			case "avg300":
				entry.Avg300, _ = strconv.ParseFloat(value, 64)
			case "total":
				entry.Total, _ = strconv.ParseInt(value, 10, 64)
			}
		}
		result[fields[0]] = entry
	}
	return result
}

// memoryPSI : pression mémoire du conteneur (memory.pressure), en % de temps bloqué.
func memoryPSI(args []string) (any, error) {
	path, err := containerCgroup(args[0])
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(filepath.Join(path, "memory.pressure"))
	if err != nil {
		return nil, err
	}
	lines := parsePressure(string(data))
	return map[string]any{"some": lines["some"], "full": lines["full"]}, nil
}

// zramStat : état du swap compressé (mm_stat : taille d'origine, compressée, mémoire occupée).
func zramStat([]string) (any, error) {
	disksize, ok := readInt(filepath.Join(zramRoot, "disksize"))
	if !ok {
		return map[string]any{"enabled": false}, nil
	}
	algorithm := ""
	if data, err := os.ReadFile(filepath.Join(zramRoot, "comp_algorithm")); err == nil {
		// La ligne liste les algorithmes, l'actif entre crochets : « lzo [zstd] lz4 ».
		for _, word := range strings.Fields(string(data)) {
			if strings.HasPrefix(word, "[") {
				algorithm = strings.Trim(word, "[]")
			}
		}
	}
	result := map[string]any{"enabled": disksize > 0, "disksize": disksize, "algorithm": algorithm}
	if data, err := os.ReadFile(filepath.Join(zramRoot, "mm_stat")); err == nil {
		fields := strings.Fields(string(data))
		names := []string{"origDataSize", "comprDataSize", "memUsedTotal"}
		for i, name := range names {
			if i < len(fields) {
				value, _ := strconv.ParseInt(fields[i], 10, 64)
				result[name] = value
			}
		}
	}
	return result, nil
}
