package main

// Horloge de l'invité : la VM n'a pas de réseau de temps (pas de NTP) et son horloge s'arrête
// pendant la veille du Mac. L'hôte envoie régulièrement son heure ; au-delà d'un écart d'une
// demi-seconde, l'invité s'y règle (TLS, jetons JWT et signatures AWS en dépendent).

import (
	"fmt"
	"strconv"
	"time"
)

// Écart toléré avant de régler l'horloge.
const clockTolerance = 500 * time.Millisecond

// setClock règle l'horloge système (clock_linux.go) ; remplaçable dans les tests.
var setClock = setSystemClock

func init() {
	register(Command{Name: "clock set", Usage: "clock set <nanosecondes depuis 1970>", MinArgs: 1, MaxArgs: 1, Run: func(args []string) (any, error) {
		if len(args[0]) > 20 {
			return nil, fmt.Errorf("heure invalide : %s", args[0])
		}
		nanos, err := strconv.ParseInt(args[0], 10, 64)
		if err != nil || nanos <= 0 {
			return nil, fmt.Errorf("heure invalide : %s", args[0])
		}
		host := time.Unix(0, nanos)
		offset := host.Sub(time.Now())
		adjusted := offset > clockTolerance || offset < -clockTolerance
		if adjusted {
			if err := setClock(host); err != nil {
				return nil, fmt.Errorf("réglage de l'horloge : %v", err)
			}
		}
		return map[string]any{"offsetMs": offset.Milliseconds(), "adjusted": adjusted}, nil
	}})
}
