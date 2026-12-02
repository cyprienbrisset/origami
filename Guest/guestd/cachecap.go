// Plafond du cache de fichiers de la VM.
//
// Virtualization.framework ne rend jamais au Mac une page de la VM déjà touchée : l'empreinte de
// la VM côté Mac est le plus haut niveau de mémoire jamais utilisé par l'invité. Or Linux garde en
// cache tout fichier lu ou écrit (images, bases de données) tant qu'il reste de la mémoire libre :
// sans plafond, l'empreinte monte jusqu'à la taille de la VM. Au-delà du plafond, l'agent demande
// au noyau de libérer le cache en trop (memory.reclaim du cgroup racine, swappiness=0 : jamais la
// mémoire des processus) ; les pages libérées servent ensuite aux allocations suivantes, sans
// toucher de nouvelle mémoire.
//
// Plafond : origami.cache=<Mio> sur la ligne de commande du noyau (pageCacheMiB dans engine.json),
// 0 pour ne rien plafonner.
package main

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"
)

var cmdlinePath = "/etc/origami/cmdline"

// Marge au-delà du plafond avant d'agir, pour ne pas réclamer quelques pages à chaque passage.
const cacheSlack = 32 << 20

// cacheCapBytes lit le plafond sur la ligne de commande du noyau (0 : aucun).
func cacheCapBytes() int64 {
	data, err := os.ReadFile(cmdlinePath)
	if err != nil {
		return 0
	}
	var mib int64
	for _, field := range strings.Fields(string(data)) {
		if value, ok := strings.CutPrefix(field, "origami.cache="); ok {
			if parsed, err := strconv.ParseInt(value, 10, 64); err == nil && parsed >= 0 {
				mib = parsed
			}
		}
	}
	return mib << 20
}

// fileCacheBytes : pages de fichiers en cache (Active(file) + Inactive(file)), hors tmpfs.
func fileCacheBytes() (int64, bool) {
	active, okActive := meminfoKiB(procRoot+"/meminfo", "Active(file):")
	inactive, okInactive := meminfoKiB(procRoot+"/meminfo", "Inactive(file):")
	if !okActive || !okInactive {
		return 0, false
	}
	return (active + inactive) << 10, true
}

func meminfoKiB(path, key string) (int64, bool) {
	data, err := os.ReadFile(path)
	if err != nil {
		return 0, false
	}
	for _, line := range strings.Split(string(data), "\n") {
		fields := strings.Fields(line)
		if len(fields) >= 2 && fields[0] == key {
			value, err := strconv.ParseInt(fields[1], 10, 64)
			return value, err == nil
		}
	}
	return 0, false
}

// trimCache libère le cache au-delà du plafond ; renvoie le nombre d'octets demandés au noyau.
func trimCache(limit int64) int64 {
	if limit <= 0 {
		return 0
	}
	cached, ok := fileCacheBytes()
	if !ok || cached <= limit+cacheSlack {
		return 0
	}
	excess := cached - limit
	// EAGAIN quand le noyau n'a pas pu tout libérer (pages en cours d'écriture) : on réessaiera.
	_ = writeControl(cgroupRoot+"/memory.reclaim", fmt.Sprintf("%d swappiness=0", excess))
	return excess
}

// capCache surveille le cache toutes les secondes, sans fin.
func capCache(limit int64) {
	if limit <= 0 {
		return
	}
	for {
		trimCache(limit)
		time.Sleep(time.Second)
	}
}
