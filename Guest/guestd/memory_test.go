package main

import (
	"bytes"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const testID = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

// fakeSystem prépare un faux /sys (cgroups, KSM, zram) et un faux /proc.
func fakeFoldSystem(t *testing.T) (container string) {
	t.Helper()
	root := t.TempDir()
	cgroupRoot = filepath.Join(root, "cgroup")
	procRoot = filepath.Join(root, "proc")
	ksmRoot = filepath.Join(root, "ksm")
	zramRoot = filepath.Join(root, "zram0")
	container = filepath.Join(cgroupRoot, "docker", testID)
	files := map[string]string{
		filepath.Join(container, "memory.current"):        "104857600\n",
		filepath.Join(container, "memory.high"):           "max\n",
		filepath.Join(container, "memory.max"):            "536870912\n",
		filepath.Join(container, "memory.reclaim"):        "",
		filepath.Join(container, "memory.swap.current"):   "4096\n",
		filepath.Join(container, "memory.swap.max"):       "max\n",
		filepath.Join(container, "memory.stat"):           "anon 62914560\nfile 41943040\ninactive_file 20971520\nactive_file 20971520\nshmem 0\nzswap 0\n",
		filepath.Join(container, "memory.pressure"):       "some avg10=1.50 avg60=0.20 avg300=0.00 total=12345\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=10\n",
		filepath.Join(container, "cgroup.freeze"):         "0\n",
		filepath.Join(container, "cpu.weight"):            "100\n",
		filepath.Join(container, "cpu.stat"):              "usage_usec 5000\nuser_usec 3000\nsystem_usec 2000\n",
		filepath.Join(container, "cgroup.procs"):          "7\n8\n",
		filepath.Join(procRoot, "7", "ksm_merging_pages"): "100\n",
		filepath.Join(procRoot, "8", "ksm_merging_pages"): "23\n",
		filepath.Join(ksmRoot, "run"):                     "1\n",
		filepath.Join(ksmRoot, "pages_to_scan"):           "200\n",
		filepath.Join(ksmRoot, "sleep_millisecs"):         "100\n",
		filepath.Join(ksmRoot, "pages_sharing"):           "2500\n",
		filepath.Join(ksmRoot, "pages_shared"):            "300\n",
		filepath.Join(zramRoot, "disksize"):               "2147483648\n",
		filepath.Join(zramRoot, "comp_algorithm"):         "lzo lzo-rle lz4 [zstd]\n",
		filepath.Join(zramRoot, "mm_stat"):                "300000000 90000000 95000000 0 95000000 0 0 0 0\n",
	}
	for path, content := range files {
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return container
}

// foldSession : connexion simulée (requêtes lues, réponses écrites).
type foldSession struct {
	in  io.Reader
	out io.Writer
}

func (s foldSession) Read(p []byte) (int, error)  { return s.in.Read(p) }
func (s foldSession) Write(p []byte) (int, error) { return s.out.Write(p) }

func ask(t *testing.T, line string) Response {
	t.Helper()
	var out bytes.Buffer
	serve(foldSession{strings.NewReader(line + "\n"), &out})
	var r Response
	if err := json.Unmarshal(out.Bytes(), &r); err != nil {
		t.Fatalf("réponse illisible %q : %v", out.String(), err)
	}
	return r
}

func okResult(t *testing.T, r Response) map[string]any {
	t.Helper()
	if !r.OK {
		t.Fatalf("échec inattendu : %s", r.Error)
	}
	return r.Result.(map[string]any)
}

func TestInvalidIdentifiersAndPathsAreRefused(t *testing.T) {
	fakeFoldSystem(t)
	for _, line := range []string{
		"memory stat ../../etc",
		"memory stat 0123",
		"memory stat " + strings.ToUpper(testID),
		"memory stat /sys/fs/cgroup",
		"memory high " + testID + " 1;rm",
		"cpu weight " + testID + " 0",
		"cpu weight " + testID + " 10001",
		"ksm tune 1 100",
		"ksm tune 200 1",
		"memory high " + testID + " 1024",
		"memory reclaim " + testID + " 0",
		"memory\tstat",
		"",
	} {
		if r := ask(t, line); r.OK {
			t.Errorf("%q aurait dû être refusé", line)
		}
	}
}

func TestMemoryStatComputesWorkingSet(t *testing.T) {
	fakeFoldSystem(t)
	got := okResult(t, ask(t, "memory stat "+testID))
	if got["anon"].(float64) != 62914560 || got["workingSet"].(float64) != 104857600-20971520 {
		t.Fatalf("composition inattendue : %v", got)
	}
	if got["ksmMerging"].(float64) != 123 {
		t.Fatalf("pages fusionnées inattendues : %v", got)
	}
	if got["high"].(float64) != -1 || got["swapMax"].(float64) != -1 {
		t.Fatalf("« max » doit valoir -1 : %v", got)
	}
}

func TestPressureIsParsed(t *testing.T) {
	fakeFoldSystem(t)
	got := okResult(t, ask(t, "memory psi "+testID))
	some := got["some"].(map[string]any)
	if some["avg10"].(float64) != 1.5 || some["total"].(float64) != 12345 {
		t.Fatalf("pression inattendue : %v", got)
	}
}

func TestMemoryHighAndReclaimWriteControlFiles(t *testing.T) {
	container := fakeFoldSystem(t)
	okResult(t, ask(t, "memory high "+testID+" 268435456"))
	if data, _ := os.ReadFile(filepath.Join(container, "memory.high")); string(data) != "268435456" {
		t.Fatalf("memory.high = %q", data)
	}
	okResult(t, ask(t, "memory high "+testID+" max"))
	if data, _ := os.ReadFile(filepath.Join(container, "memory.high")); string(data) != "max" {
		t.Fatalf("memory.high = %q", data)
	}
	okResult(t, ask(t, "memory reclaim "+testID+" 52428800"))
	if data, _ := os.ReadFile(filepath.Join(container, "memory.reclaim")); string(data) != "52428800" {
		t.Fatalf("memory.reclaim = %q", data)
	}
}

func TestCgroupFoundThroughProcWhenNotInUsualPlaces(t *testing.T) {
	container := fakeFoldSystem(t)
	moved := filepath.Join(cgroupRoot, "custom", "docker-"+testID+".scope")
	if err := os.MkdirAll(filepath.Dir(moved), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(container, moved); err != nil {
		t.Fatal(err)
	}
	os.MkdirAll(filepath.Join(procRoot, "42"), 0o755)
	os.WriteFile(filepath.Join(procRoot, "42", "cgroup"), []byte("0::/custom/docker-"+testID+".scope\n"), 0o644)
	path, err := containerCgroup(testID)
	if err != nil || path != moved {
		t.Fatalf("cgroup = %q, %v", path, err)
	}
	// Les « .. » sont neutralisés : rien n’est cherché hors de la racine des cgroups.
	os.WriteFile(filepath.Join(procRoot, "42", "cgroup"), []byte("0::/../../docker-"+testID+"\n"), 0o644)
	os.RemoveAll(moved)
	if _, err := containerCgroup(testID); err == nil {
		t.Fatal("le chemin hors racine aurait dû être refusé")
	}
}

func TestZramStat(t *testing.T) {
	fakeFoldSystem(t)
	got := okResult(t, ask(t, "zram stat"))
	if got["algorithm"] != "zstd" || got["comprDataSize"].(float64) != 90000000 {
		t.Fatalf("zram inattendu : %v", got)
	}
}

func TestSeveralRequestsOnOneConnection(t *testing.T) {
	fakeFoldSystem(t)
	var out bytes.Buffer
	serve(foldSession{strings.NewReader("hello\nksm stat\nnope\n"), &out})
	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 3 || !strings.Contains(lines[0], `"memory stat"`) || !strings.Contains(lines[2], `"ok":false`) {
		t.Fatalf("réponses inattendues : %v", lines)
	}
}

func TestOverlongRequestIsRefused(t *testing.T) {
	if r := ask(t, "hello "+strings.Repeat("a", 2000)); r.OK {
		t.Fatal("une ligne trop longue doit être refusée")
	}
}
