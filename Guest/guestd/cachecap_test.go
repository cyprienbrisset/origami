package main

import (
	"os"
	"path/filepath"
	"testing"
)

func fakeCacheSystem(t *testing.T, cmdline, meminfo string) {
	t.Helper()
	root := t.TempDir()
	cgroupRoot = filepath.Join(root, "cgroup")
	procRoot = filepath.Join(root, "proc")
	cmdlinePath = filepath.Join(root, "cmdline")
	for path, content := range map[string]string{
		filepath.Join(cgroupRoot, "memory.reclaim"): "",
		filepath.Join(procRoot, "meminfo"):          meminfo,
		cmdlinePath:                                 cmdline,
	} {
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

const meminfo = "MemTotal:  4019916 kB\nActive(file):  102400 kB\nInactive(file):  921600 kB\nShmem:  2048 kB\n"

func TestCacheCapFromCommandLine(t *testing.T) {
	fakeCacheSystem(t, "console=hvc0 origami.cache=512 psi=1\n", meminfo)
	if got := cacheCapBytes(); got != 512<<20 {
		t.Fatalf("plafond = %d", got)
	}
	fakeCacheSystem(t, "console=hvc0 origami.cache=-3\n", meminfo)
	if got := cacheCapBytes(); got != 0 {
		t.Fatalf("plafond négatif accepté : %d", got)
	}
}

func TestTrimCacheReclaimsOnlyTheExcessWithoutSwap(t *testing.T) {
	fakeCacheSystem(t, "", meminfo) // 1000 Mio de cache
	if asked := trimCache(512 << 20); asked != (1000-512)<<20 {
		t.Fatalf("demandé %d", asked)
	}
	data, _ := os.ReadFile(filepath.Join(cgroupRoot, "memory.reclaim"))
	if string(data) != "511705088 swappiness=0" {
		t.Fatalf("memory.reclaim = %q", data)
	}
}

func TestTrimCacheLeavesSmallCachesAlone(t *testing.T) {
	fakeCacheSystem(t, "", meminfo)
	if asked := trimCache(990 << 20); asked != 0 {
		t.Fatalf("réclamation dans la marge : %d", asked)
	}
	if asked := trimCache(0); asked != 0 {
		t.Fatalf("réclamation sans plafond : %d", asked)
	}
}
