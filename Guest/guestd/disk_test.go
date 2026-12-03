package main

import "testing"

func TestDiskCommandsCoverOnlyMountedDisks(t *testing.T) {
	diskMounted = func(path string) bool { return path == "/var/lib/origami" }
	diskSpace = func(string) (uint64, uint64, error) { return 100, 40, nil }
	diskTrim = func(string) (uint64, error) { return 25, nil }
	defer func() { diskMounted, diskSpace, diskTrim = isMountPoint, filesystemSpace, trimFilesystem }()

	stat := call(t, "disk stat")
	data, _ := stat.Result.(map[string]any)["data"].(map[string]any)
	if !stat.OK || data["free"] != float64(40) || stat.Result.(map[string]any)["volumes"] != nil {
		t.Fatalf("disk stat : %+v", stat)
	}
	trim := call(t, "disk trim")
	if !trim.OK || trim.Result.(map[string]any)["data"] != float64(25) {
		t.Fatalf("disk trim : %+v", trim)
	}
	if call(t, "disk trim /etc").OK {
		t.Fatal("argument accepté")
	}
}
