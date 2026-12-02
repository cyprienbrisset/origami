// Famille « traffic » : connexions TCP réelles entre conteneurs, pour montrer les appels en direct
// sur le schéma. Lues dans le suivi de connexions du noyau (conntrack, comptage des octets activé
// par boot.sh) ; l'hôte compare deux relevés pour en tirer le débit de chaque liaison.
package main

import (
	"strconv"
	"strings"
)

// Flow : une connexion TCP vue par le noyau, sens de l'appel (client → serveur) et octets échangés.
type Flow struct {
	Source      string `json:"src"`
	Destination string `json:"dst"`
	SourcePort  int    `json:"sport"`
	Port        int    `json:"dport"`
	Bytes       int64  `json:"bytes"`
	State       string `json:"state"`
}

// Au plus tant de connexions renvoyées (les plus actives) : une réponse tient toujours sur une ligne raisonnable.
const maxFlows = 2000

func init() {
	register(Command{Name: "traffic flows", Usage: "traffic flows", Run: trafficFlows})
}

func trafficFlows([]string) (any, error) {
	output, err := runner.Run("/usr/sbin/conntrack", "-L", "-p", "tcp")
	if err != nil {
		return nil, err
	}
	flows := parseConntrack(string(output))
	if len(flows) > maxFlows {
		sortFlowsByBytes(flows)
		flows = flows[:maxFlows]
	}
	return flows, nil
}

// parseConntrack lit la sortie de « conntrack -L » : pour chaque ligne, le premier quadruplet
// src/dst/sport/dport est le sens d'origine (le client), les octets des deux sens sont additionnés.
func parseConntrack(text string) []Flow {
	var flows []Flow
	for _, line := range strings.Split(text, "\n") {
		fields := strings.Fields(line)
		if len(fields) < 4 || fields[0] != "tcp" {
			continue
		}
		var flow Flow
		seen := map[string]bool{}
		for index, field := range fields {
			if index == 3 && !strings.Contains(field, "=") {
				flow.State = field
			}
			key, value, ok := strings.Cut(field, "=")
			if !ok {
				continue
			}
			switch key {
			case "src", "dst", "sport", "dport":
				if seen[key] {
					continue // quadruplet de réponse : déjà connu par le sens d'origine
				}
				seen[key] = true
				switch key {
				case "src":
					flow.Source = value
				case "dst":
					flow.Destination = value
				case "sport":
					flow.SourcePort, _ = strconv.Atoi(value)
				case "dport":
					flow.Port, _ = strconv.Atoi(value)
				}
			case "bytes":
				if count, err := strconv.ParseInt(value, 10, 64); err == nil {
					flow.Bytes += count
				}
			}
		}
		if flow.Source != "" && flow.Destination != "" && flow.Port > 0 {
			flows = append(flows, flow)
		}
	}
	return flows
}

func sortFlowsByBytes(flows []Flow) {
	for i := 1; i < len(flows); i++ {
		for j := i; j > 0 && flows[j].Bytes > flows[j-1].Bytes; j-- {
			flows[j], flows[j-1] = flows[j-1], flows[j]
		}
	}
}
