// Familles « cpu » et « ksm » : poids CPU par conteneur (R1), activité CPU (M1, M6) et réglage
// du balayage KSM guidé par le moteur (M3). Aucune valeur n'est écrite sans être bornée.
package main

import (
	"errors"
	"path/filepath"
	"strconv"
)

var ksmRoot = "/sys/kernel/mm/ksm"

// Bornes du réglage KSM : de « presque arrêté » à « rafale » (≈ 1 cœur au plus).
const (
	minPagesToScan = 16
	maxPagesToScan = 8000
	minSleepMillis = 10
	maxSleepMillis = 2000
)

func init() {
	register(Command{Name: "cpu weight", Usage: "cpu weight <id> <1-10000>", MinArgs: 2, MaxArgs: 2, Run: cpuWeight})
	register(Command{Name: "cpu stat", Usage: "cpu stat <id>", MinArgs: 1, MaxArgs: 1, Run: cpuStat})
	register(Command{Name: "ksm tune", Usage: "ksm tune <pages_to_scan> <sleep_ms>", MinArgs: 2, MaxArgs: 2, Run: ksmTune})
	register(Command{Name: "ksm stat", Usage: "ksm stat", Run: ksmStat})
}

func boundedInt(text string, low, high int64) (int64, error) {
	value, err := strconv.ParseInt(text, 10, 64)
	if err != nil || value < low || value > high {
		return 0, errors.New("valeur hors limites (" + strconv.FormatInt(low, 10) + " à " + strconv.FormatInt(high, 10) + ")")
	}
	return value, nil
}

// cpuWeight : part relative du CPU (cpu.weight, 100 par défaut).
func cpuWeight(args []string) (any, error) {
	path, err := containerCgroup(args[0])
	if err != nil {
		return nil, err
	}
	weight, err := boundedInt(args[1], 1, 10000)
	if err != nil {
		return nil, err
	}
	if err := writeControl(filepath.Join(path, "cpu.weight"), strconv.FormatInt(weight, 10)); err != nil {
		return nil, err
	}
	return map[string]any{"weight": weight}, nil
}

// cpuStat : temps CPU cumulé du conteneur (µs) et poids courant.
func cpuStat(args []string) (any, error) {
	path, err := containerCgroup(args[0])
	if err != nil {
		return nil, err
	}
	stat, err := keyValues(filepath.Join(path, "cpu.stat"))
	if err != nil {
		return nil, err
	}
	weight, _ := readInt(filepath.Join(path, "cpu.weight"))
	return map[string]any{"usageUsec": stat["usage_usec"], "userUsec": stat["user_usec"], "systemUsec": stat["system_usec"],
		"throttledUsec": stat["throttled_usec"], "weight": weight, "frozen": frozen(path)}, nil
}

func ksmTune(args []string) (any, error) {
	pages, err := boundedInt(args[0], minPagesToScan, maxPagesToScan)
	if err != nil {
		return nil, err
	}
	sleep, err := boundedInt(args[1], minSleepMillis, maxSleepMillis)
	if err != nil {
		return nil, err
	}
	if err := writeControl(filepath.Join(ksmRoot, "pages_to_scan"), strconv.FormatInt(pages, 10)); err != nil {
		return nil, err
	}
	if err := writeControl(filepath.Join(ksmRoot, "sleep_millisecs"), strconv.FormatInt(sleep, 10)); err != nil {
		return nil, err
	}
	return map[string]any{"pagesToScan": pages, "sleepMillisecs": sleep}, nil
}

// ksmStat : compteurs KSM ; pages_scanned (noyau ≥ 6.6) permet de mesurer le rendement.
func ksmStat([]string) (any, error) {
	read := func(name string) int64 {
		value, _ := readInt(filepath.Join(ksmRoot, name))
		return value
	}
	if _, ok := readInt(filepath.Join(ksmRoot, "run")); !ok {
		return nil, errors.New("KSM indisponible")
	}
	return map[string]any{
		"run":            read("run"),
		"pagesShared":    read("pages_shared"),
		"pagesSharing":   read("pages_sharing"),
		"pagesUnshared":  read("pages_unshared"),
		"pagesVolatile":  read("pages_volatile"),
		"pagesScanned":   read("pages_scanned"),
		"fullScans":      read("full_scans"),
		"pagesToScan":    read("pages_to_scan"),
		"sleepMillisecs": read("sleep_millisecs"),
		"generalProfit":  read("general_profit"),
	}, nil
}
