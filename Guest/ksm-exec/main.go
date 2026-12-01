// origami-ksm-exec : autorise la fusion des pages mémoire identiques (KSM) pour un processus
// et tous ses descendants, puis exécute la commande donnée.
//
// Lancé devant dockerd, il permet au noyau de l'atelier de ne garder qu'un exemplaire des
// pages identiques entre conteneurs : l'interpréteur, le runtime et les bibliothèques chargés
// par dix conteneurs semblables n'occupent la mémoire qu'une fois.
package main

import (
	"fmt"
	"os"
	"os/exec"
	"syscall"
)

// PR_SET_MEMORY_MERGE (Linux 6.4+) : hérité par les processus enfants et conservé par execve.
const prSetMemoryMerge = 67

// ADDR_NO_RANDOMIZE : désactive le placement aléatoire en mémoire (ASLR). Hérité par les
// enfants et conservé par execve : en mode « mémoire dense », deux conteneurs identiques
// placent leurs données aux mêmes adresses, ce qui rend leurs pages fusionnables.
const addrNoRandomize = 0x0040000

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage : origami-ksm-exec <commande> [arguments…]")
		os.Exit(2)
	}
	if _, _, errno := syscall.RawSyscall6(syscall.SYS_PRCTL, prSetMemoryMerge, 1, 0, 0, 0, 0); errno != 0 {
		fmt.Fprintf(os.Stderr, "origami-ksm-exec : KSM indisponible (%v), poursuite sans fusion\n", errno)
	}
	if os.Getenv("ORIGAMI_DENSE_MEMORY") == "1" {
		// Lecture de la personnalité courante ; en cas d'échec, on ne modifie rien.
		current, _, errno := syscall.RawSyscall(syscall.SYS_PERSONALITY, 0xffffffff, 0, 0)
		if errno != 0 || int32(current) < 0 {
			fmt.Fprintf(os.Stderr, "origami-ksm-exec : personnalité illisible (%v), placement aléatoire conservé\n", errno)
		} else if _, _, errno := syscall.RawSyscall(syscall.SYS_PERSONALITY, (current&0xffffffff)|addrNoRandomize, 0, 0); errno != 0 {
			fmt.Fprintf(os.Stderr, "origami-ksm-exec : placement déterministe indisponible (%v)\n", errno)
		} else {
			fmt.Fprintln(os.Stderr, "origami-ksm-exec : mémoire dense active (ASLR désactivée pour les conteneurs)")
		}
	}
	path, err := exec.LookPath(os.Args[1])
	if err != nil {
		fmt.Fprintf(os.Stderr, "origami-ksm-exec : %v\n", err)
		os.Exit(127)
	}
	if err := syscall.Exec(path, os.Args[1:], os.Environ()); err != nil {
		fmt.Fprintf(os.Stderr, "origami-ksm-exec : %v\n", err)
		os.Exit(126)
	}
}
