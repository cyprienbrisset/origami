// origami-guestd : agent invité d'Origami.
//
// Il exécute, à la demande de l'hôte seulement, un petit nombre d'opérations privilégiées de la
// VM qu'aucune API existante n'expose (sous-volumes btrfs des volumes copie-à-l'écriture, et
// réglages mémoire/CPU des plis). Il n'écoute que sur vsock, refuse de démarrer si le vsock en
// boucle locale est chargé (un conteneur pourrait alors le joindre) et n'accepte que les
// connexions venues de l'hôte (CID 2). Voir registry.go pour le protocole.
package main

import (
	"flag"
	"fmt"
	"os"
	"time"
)

// Port vsock de l'agent (WorkshopConfiguration.guestPort côté hôte).
const defaultPort = 2380

// CID de l'hôte (VMADDR_CID_HOST) : seul interlocuteur admis.
const hostCID = 2

// Délai d'inactivité d'une connexion.
const idleTimeout = 2 * time.Minute

func main() {
	port := flag.Uint("port", defaultPort, "port vsock d'écoute")
	stdio := flag.Bool("stdio", false, "traiter une seule session sur l'entrée et la sortie standard (essais)")
	flag.Parse()

	if *stdio {
		serve(stdioConn{})
		return
	}
	if _, err := os.Stat("/sys/module/vsock_loopback"); err == nil {
		fmt.Fprintln(os.Stderr, "origami-guestd : vsock_loopback chargé, agent non exposé")
		time.Sleep(30 * time.Second)
		os.Exit(1)
	}
	go capCache(cacheCapBytes())
	if err := listenVsock(uint32(*port), hostCID, idleTimeout); err != nil {
		fmt.Fprintf(os.Stderr, "origami-guestd : %v\n", err)
		time.Sleep(5 * time.Second)
		os.Exit(1)
	}
}

// stdioConn : session sur l'entrée et la sortie standard.
type stdioConn struct{}

func (stdioConn) Read(p []byte) (int, error)  { return os.Stdin.Read(p) }
func (stdioConn) Write(p []byte) (int, error) { return os.Stdout.Write(p) }
