package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestCPUWeightIsWritten(t *testing.T) {
	container := fakeFoldSystem(t)
	okResult(t, ask(t, "cpu weight "+testID+" 1000"))
	if data, _ := os.ReadFile(filepath.Join(container, "cpu.weight")); string(data) != "1000" {
		t.Fatalf("cpu.weight = %q", data)
	}
	got := okResult(t, ask(t, "cpu stat "+testID))
	if got["usageUsec"].(float64) != 5000 || got["weight"].(float64) != 1000 {
		t.Fatalf("cpu stat inattendu : %v", got)
	}
}

func TestKSMTuneAndStat(t *testing.T) {
	fakeFoldSystem(t)
	okResult(t, ask(t, "ksm tune 2000 20"))
	if data, _ := os.ReadFile(filepath.Join(ksmRoot, "pages_to_scan")); string(data) != "2000" {
		t.Fatalf("pages_to_scan = %q", data)
	}
	got := okResult(t, ask(t, "ksm stat"))
	if got["pagesSharing"].(float64) != 2500 || got["sleepMillisecs"].(float64) != 20 {
		t.Fatalf("ksm stat inattendu : %v", got)
	}
}
