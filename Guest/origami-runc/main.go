// origami-runc : runtime OCI d'Origami, intercalé devant runc.
//
// En mode « mémoire dense » (ORIGAMI_DENSE_MEMORY=1, hérité de dockerd), il ajoute à chaque
// conteneur, juste avant sa création, les réglages qui rendent le démarrage des runtimes
// déterministe : deux conteneurs semblables produisent alors des pages mémoire identiques,
// que le noyau fusionne (KSM). Un réglage déjà défini par le conteneur n'est jamais modifié.
// En cas de doute, il s'efface et laisse runc travailler seul.
package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

const realRuntime = "/usr/bin/runc"

// Réglages de déterminisme par runtime, vérifiés par la mesure (PRD §21.5).
var determinism = map[string]string{
	"PYTHONHASHSEED": "0",
}

func main() {
	if os.Getenv("ORIGAMI_DENSE_MEMORY") == "1" {
		if bundle, ok := bundleFor(os.Args[1:]); ok {
			_ = injectEnvironment(filepath.Join(bundle, "config.json"))
		}
	}
	args := append([]string{realRuntime}, os.Args[1:]...)
	if err := syscall.Exec(realRuntime, args, os.Environ()); err != nil {
		os.Stderr.WriteString("origami-runc : " + err.Error() + "\n")
		os.Exit(127)
	}
}

// bundleFor retourne le dossier du conteneur pour la commande `create` (ou `run`).
func bundleFor(args []string) (string, bool) {
	isCreate := false
	bundle := ""
	for i := 0; i < len(args); i++ {
		switch {
		case args[i] == "create" || args[i] == "run":
			isCreate = true
		case (args[i] == "--bundle" || args[i] == "-b") && i+1 < len(args):
			bundle = args[i+1]
			i++
		case strings.HasPrefix(args[i], "--bundle="):
			bundle = strings.TrimPrefix(args[i], "--bundle=")
		}
	}
	if !isCreate {
		return "", false
	}
	if bundle == "" {
		bundle, _ = os.Getwd()
	}
	return bundle, bundle != ""
}

// injectEnvironment ajoute les variables absentes à process.env, sans toucher au reste du fichier.
func injectEnvironment(path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var spec map[string]json.RawMessage
	if err := json.Unmarshal(data, &spec); err != nil {
		return err
	}
	var process map[string]json.RawMessage
	if err := json.Unmarshal(spec["process"], &process); err != nil {
		return err
	}
	var env []string
	if raw, ok := process["env"]; ok {
		if err := json.Unmarshal(raw, &env); err != nil {
			return err
		}
	}
	defined := map[string]bool{}
	for _, entry := range env {
		defined[strings.SplitN(entry, "=", 2)[0]] = true
	}
	changed := false
	for key, value := range determinism {
		if !defined[key] {
			env = append(env, key+"="+value)
			changed = true
		}
	}
	if !changed {
		return nil
	}
	if process["env"], err = json.Marshal(env); err != nil {
		return err
	}
	if spec["process"], err = json.Marshal(process); err != nil {
		return err
	}
	out, err := json.Marshal(spec)
	if err != nil {
		return err
	}
	info, err := os.Stat(path)
	if err != nil {
		return err
	}
	return os.WriteFile(path, out, info.Mode())
}
