package main

import (
	"fmt"
	"testing"
	"time"
)

func TestClockFollowsTheHostBeyondTolerance(t *testing.T) {
	var set []time.Time
	setClock = func(t time.Time) error { set = append(set, t); return nil }
	defer func() { setClock = setSystemClock }()

	// Heure voisine : rien n'est réglé.
	if r := call(t, fmt.Sprintf("clock set %d", time.Now().UnixNano())); !r.OK || len(set) != 0 {
		t.Fatalf("réglage inutile : %+v %v", r, set)
	}
	// Après une nuit de veille, l'hôte est en avance de 8 h : l'invité s'y règle.
	host := time.Now().Add(8 * time.Hour)
	r := call(t, fmt.Sprintf("clock set %d", host.UnixNano()))
	if !r.OK || len(set) != 1 || !set[0].Equal(host) {
		t.Fatalf("horloge non réglée : %+v %v", r, set)
	}
	for _, bad := range []string{"clock set 0", "clock set -5", "clock set abc", "clock set 123456789012345678901"} {
		if call(t, bad).OK {
			t.Fatalf("accepté : %s", bad)
		}
	}
}
