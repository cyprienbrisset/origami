package main

// Registre des commandes et protocole de l'agent invité.
//
// Protocole (une connexion vsock peut porter plusieurs requêtes) :
//   - requête : une ligne ASCII terminée par « \n », au plus 1024 octets, faite de jetons séparés
//     par une seule espace. Les premiers jetons nomment la commande (« subvolume create »), les
//     suivants sont ses arguments. Chaque jeton respecte [A-Za-z0-9_.:=@+-]{1,128} ; chaque
//     commande valide ensuite ses propres arguments.
//   - réponse : une ligne JSON, {"ok":true,"result":…} ou {"ok":false,"error":"…"}.
//
// Aucune chaîne reçue n'est jamais interprétée par un shell : les commandes appellent des
// programmes par leur chemin, avec des arguments déjà validés (voir Runner).
//
// Chaque famille de commandes vit dans son propre fichier (volumes.go, memory.go…) et s'inscrit
// depuis sa fonction init() avec register(). Rien d'autre n'est à modifier pour en ajouter une.

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os/exec"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

// Version du protocole, renvoyée par « hello ».
const protocolVersion = 1

// Taille maximale d'une ligne de requête (fin de ligne comprise).
const maxLine = 1024

// Command : une commande de l'agent.
type Command struct {
	// Name : jetons de la commande séparés par une espace, par exemple « subvolume create ».
	Name string
	// Usage : forme attendue, citée dans les messages d'erreur.
	Usage string
	// Nombre d'arguments admis après le nom.
	MinArgs, MaxArgs int
	// Run reçoit les arguments (jetons déjà conformes au protocole, à valider plus finement).
	Run func(args []string) (any, error)
}

var (
	registryLock sync.RWMutex
	commands     = map[string]Command{}
	facts        = map[string]func() any{}
)

// register inscrit une commande ; un nom en double est une erreur de programmation.
func register(command Command) {
	registryLock.Lock()
	defer registryLock.Unlock()
	if _, exists := commands[command.Name]; exists {
		panic("commande en double : " + command.Name)
	}
	commands[command.Name] = command
}

// registerFact ajoute une information à la réponse de « hello » (état d'une famille de commandes).
func registerFact(name string, fact func() any) {
	registryLock.Lock()
	defer registryLock.Unlock()
	facts[name] = fact
}

func init() {
	register(Command{Name: "hello", Usage: "hello", Run: func([]string) (any, error) {
		registryLock.RLock()
		names := make([]string, 0, len(commands))
		for name := range commands {
			names = append(names, name)
		}
		collected := map[string]any{}
		for name, fact := range facts {
			collected[name] = fact()
		}
		registryLock.RUnlock()
		sort.Strings(names)
		return map[string]any{"version": protocolVersion, "commands": names, "facts": collected}, nil
	}})
}

var tokenPattern = regexp.MustCompile(`^[A-Za-z0-9_.:=@+-]{1,128}$`)
var namePattern = regexp.MustCompile(`^[a-z0-9][a-z0-9_.-]{0,127}$`)

// validName : nom de ressource (sous-volume…) sûr comme composant de chemin.
func validName(name string) bool {
	return namePattern.MatchString(name)
}

// Response : réponse d'une ligne.
type Response struct {
	OK     bool   `json:"ok"`
	Result any    `json:"result,omitempty"`
	Error  string `json:"error,omitempty"`
}

// dispatch traite une ligne de requête (sans sa fin de ligne).
func dispatch(line string) Response {
	if line == "" {
		return Response{Error: "requête vide"}
	}
	tokens := strings.Split(line, " ")
	for _, token := range tokens {
		if !tokenPattern.MatchString(token) {
			return Response{Error: "jeton invalide"}
		}
	}
	registryLock.RLock()
	var command Command
	found := false
	var args []string
	// Le nom le plus long l'emporte (« subvolume create » avant « subvolume »).
	for length := min(len(tokens), 3); length >= 1 && !found; length-- {
		command, found = commands[strings.Join(tokens[:length], " ")]
		args = tokens[length:]
	}
	registryLock.RUnlock()
	if !found {
		return Response{Error: "commande inconnue"}
	}
	if len(args) < command.MinArgs || len(args) > command.MaxArgs {
		return Response{Error: "usage : " + command.Usage}
	}
	result, err := command.Run(args)
	if err != nil {
		return Response{Error: err.Error()}
	}
	if result == nil {
		result = map[string]any{}
	}
	return Response{OK: true, Result: result}
}

// serve traite les requêtes d'une connexion jusqu'à sa fermeture.
func serve(conn io.ReadWriter) {
	reader := bufio.NewReaderSize(conn, maxLine)
	encoder := json.NewEncoder(conn)
	for {
		line, err := readLine(reader)
		if errors.Is(err, errLineTooLong) {
			_ = encoder.Encode(Response{Error: "ligne trop longue"})
			return
		}
		if err != nil {
			return
		}
		if encoder.Encode(dispatch(line)) != nil {
			return
		}
	}
}

var errLineTooLong = errors.New("ligne trop longue")

func readLine(reader *bufio.Reader) (string, error) {
	line, err := reader.ReadSlice('\n')
	if errors.Is(err, bufio.ErrBufferFull) {
		return "", errLineTooLong
	}
	if err != nil {
		return "", err
	}
	return strings.TrimSuffix(strings.TrimSuffix(string(line), "\n"), "\r"), nil
}

// Runner exécute un programme sans shell et renvoie sa sortie standard.
type Runner interface {
	Run(name string, args ...string) ([]byte, error)
}

// runner : remplacé par un exécuteur simulé dans les tests.
var runner Runner = execRunner{timeout: 60 * time.Second}

type execRunner struct{ timeout time.Duration }

func (r execRunner) Run(name string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), r.timeout)
	defer cancel()
	command := exec.CommandContext(ctx, name, args...)
	var stderr strings.Builder
	command.Stderr = &stderr
	out, err := command.Output()
	if err != nil {
		message := strings.TrimSpace(stderr.String())
		if len(message) > 300 {
			message = message[:300]
		}
		return out, fmt.Errorf("%s : %v %s", name, err, message)
	}
	return out, nil
}
