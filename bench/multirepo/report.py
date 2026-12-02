#!/usr/bin/env python3
"""Tableau comparatif Origami / moteur de référence à partir des résultats de bench/multirepo/run.sh.

    python3 bench/multirepo/report.py <dossier> > tableau.md

Lit <dossier>/results-origami.jsonl et results-reference.jsonl ; écrit un tableau Markdown
(mesure, Origami, référence, écart) et, avec --json <fichier>, les mesures brutes fusionnées.
"""
import json
import sys

ROWS = [
    ("cold_start", "Démarrage à froid du moteur → API Docker", "s", "lower"),
    ("up_main.keycloak_ready", "Infra du projet démarrée (8 services) → Keycloak répond", "s", "lower"),
    ("idle.host_mb", "Mémoire prise au Mac, moteur au repos", "Mio", "lower"),
    ("one_branch.host_mb", "Mémoire prise au Mac, 1 branche", "Mio", "lower"),
    ("one_branch.guest_mb", "Mémoire utilisée dans la VM, 1 branche", "Mio", "lower"),
    ("io.fsync_per_s", "fsync par seconde dans un volume (pg_test_fsync)", "fsync/s", "higher"),
    ("io.read_5000_files", "Lecture de 5 000 fichiers du Mac depuis un conteneur", "s", "lower"),
    ("branch_with_data", "Nouvelle branche avec une copie de la base (2 M lignes)", "s", "lower"),
    ("three_branches.containers", "Conteneurs pour 3 branches", "", "lower"),
    ("three_branches.host_mb", "Mémoire prise au Mac, 3 branches", "Mio", "lower"),
    ("three_branches.guest_mb", "Mémoire utilisée dans la VM, 3 branches", "Mio", "lower"),
    ("two_paused.guest_mb", "Mémoire dans la VM, 2 branches sur 3 en pause/endormies", "Mio", "lower"),
]


def load(path):
    values = {}
    try:
        with open(path) as handle:
            for line in handle:
                line = line.strip()
                if line.startswith("{"):
                    entry = json.loads(line)
                    values[entry["metric"]] = entry["value"]
    except FileNotFoundError:
        pass
    return values


def number(value):
    if value is None:
        return "—"
    text = f"{value:,.1f}" if isinstance(value, float) and value % 1 else f"{int(value):,}"
    return text.replace(",", " ").replace(".", ",")


def main():
    folder = sys.argv[1]
    origami = load(f"{folder}/results-origami.jsonl")
    reference = load(f"{folder}/results-reference.jsonl")
    print("| Mesure | Origami | Référence | Écart |")
    print("|---|---:|---:|---|")
    for key, label, unit, better in ROWS:
        a, b = origami.get(key), reference.get(key)
        suffix = f" {unit}" if unit else ""
        gap = "—"
        if a and b:
            ratio = a / b
            winner = "Origami" if (ratio < 1) == (better == "lower") else "Référence"
            factor = max(ratio, 1 / ratio)
            gap = "égalité" if factor < 1.1 else f"{winner} ×{number(round(factor, 1))}"
        print(f"| {label} | {number(a)}{suffix if a is not None else ''} | {number(b)}{suffix if b is not None else ''} | {gap} |")
    if "--json" in sys.argv:
        out = sys.argv[sys.argv.index("--json") + 1]
        with open(out, "w") as handle:
            json.dump({"origami": origami, "reference": reference}, handle, indent=2, ensure_ascii=False)


if __name__ == "__main__":
    main()
