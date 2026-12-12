#!/usr/bin/env bash
# Legt die PRs aus prs.txt auf ein Remux-Release. Aufruf im Klon von lostb1t/remux (Remote origin), ausgecheckt auf <ref>:
#   merge-prs.sh <ref> <prs.txt> [--dry-run]
# <ref> ist das Release-Tag (z. B. v0.42.0) oder zum Probieren ein beliebiger Stand (origin/main).
# --dry-run zeigt nur, welche PRs eingebaut würden, und merged nichts.
#
# „Steckt schon in <ref>“ gilt, wenn
#   1. der PR-Kopf Vorfahr von <ref> ist (normaler Merge), oder
#   2. GitHub den PR als gemergt meldet und sein Merge-Commit Vorfahr von <ref> ist (auch Squash/Rebase: dort ist der
#      Merge-Commit der neue Commit auf main), oder
#   3. nur wenn die GitHub-API nicht antwortet (Limit ohne Anmeldung: 60/h) oder der PR ohne Merge geschlossen wurde:
#      sein Inhalt schon in <ref> steht (git cherry je Commit oder patch-id des ganzen PR-Diffs, z. B. von Hand
#      übernommen).
# Gemergt, aber noch in keinem Release: wird weiter eingebaut.
# Ohne Merge geschlossen und Inhalt nicht im Release: Abbruch (prs.txt prüfen, Ersatz-PR?).
# Einbauen: per Merge; zweigt der PR von einem upstream-Stand nach <ref> ab, nur seine eigenen Commits (cherry-pick).
# GH_TOKEN wird genutzt, wenn gesetzt; ohne geht es auch.
set -euo pipefail

ref=$1; list=$2; dry=${3:-}
UPSTREAM=${UPSTREAM:-lostb1t/remux}
FORK=${GITHUB_REPOSITORY:-Trident6355/remux}

pr_info() {  # gibt "state merged_at merge_commit_sha" aus oder nichts, wenn die API nicht antwortet
  local auth=()
  [ -n "${GH_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GH_TOKEN")
  curl -fsS --retry 2 ${auth[@]+"${auth[@]}"} -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$UPSTREAM/pulls/$1" 2>/dev/null |
    python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["state"], d.get("merged_at") or "-", d.get("merge_commit_sha") or "-")' \
    2>/dev/null || true
}

content_in() {  # Inhalt von pr-$1 schon in $ref?
  local b="pr-$1" mb pid
  mb=$(git merge-base "$b" "$ref") || return 1
  if ! git cherry "$ref" "$b" "$mb" | grep -q '^+'; then
    why="alle Commits inhaltlich in $ref (git cherry)"; return 0
  fi
  pid=$(git diff "$mb" "$b" | git patch-id --stable | cut -d' ' -f1)
  if [ -n "$pid" ] && git log -p --no-merges "$mb..$ref" | git patch-id --stable | grep -q "^$pid "; then
    why="Gesamt-Diff steckt als ein Commit in $ref (patch-id)"; return 0
  fi
  return 1
}

in_release() {  # 0 = schon drin (Grund in $why), 1 = einbauen, 2 = ohne Merge geschlossen
  local p=$1 info state merged sha
  why=""
  if git merge-base --is-ancestor "pr-$p" "$ref"; then why="PR-Kopf ist Vorfahr von $ref"; return 0; fi
  info=$(pr_info "$p")
  if [ -z "$info" ]; then
    echo "::warning::GitHub-API für PR #$p nicht erreichbar, prüfe nur den Inhalt"
    content_in "$p" && return 0
    return 1
  fi
  read -r state merged sha <<<"$info"
  if [ "$merged" != "-" ]; then
    if git cat-file -e "$sha^{commit}" 2>/dev/null && git merge-base --is-ancestor "$sha" "$ref"; then
      why="gemergt als ${sha:0:10}, in $ref enthalten"; return 0
    fi
    echo "PR #$p ist gemergt (${sha:0:10}), aber noch nicht in $ref: wird weiter eingebaut"
    return 1
  fi
  if [ "$state" = "closed" ]; then
    content_in "$p" && return 0
    return 2
  fi
  return 1
}

# Der Workflow klont upstream als Teilklon (--filter=blob:none). Inhalte, die nur in einem PR-Kopf oder im Fork stehen,
# kann Git beim Merge nicht bei upstream nachladen („not our ref“, Build 47 auf v0.44.0). Darum hier einmal vollständig
# machen: Filter aus, Release-Stand ohne Filter neu holen; alle folgenden fetch-Aufrufe holen dann ganze Objekte.
if [ "$(git config --get remote.origin.promisor || true)" = true ]; then
  git config --unset remote.origin.partialclonefilter || true
  git config remote.origin.promisor false
  git fetch -q --refetch origin "+refs/tags/$ref:refs/tags/$ref" 2>/dev/null || git fetch -q --refetch origin "$ref"
fi

applied=""
# Zeile: "<PR-Nummer> [branch=<Zweig im Fork>] Kommentar". Mit branch= wird statt des PR-Kopfs ein an das Release
# angepasster Zweig aus diesem Fork genommen; ob der PR schon im Release steckt, zählt weiter am PR.
while read -r p rest; do
  case "$p" in ''|\#*) continue;; esac
  git fetch -q origin "+pull/$p/head:pr-$p"
  rc=0; in_release "$p" || rc=$?
  if [ $rc -eq 0 ]; then echo "PR #$p ist in $ref enthalten ($why): übersprungen"; continue; fi
  if [ $rc -eq 2 ]; then
    echo "::error::PR #$p wurde ohne Merge geschlossen. prs.txt prüfen (Ersatz-PR?), dann neu starten."; exit 1
  fi
  src="pr-$p"
  # branch=A,B,…: angepasste Zweige des Forks, ältester zuerst. Genommen wird der letzte, dessen upstream-Stand schon in
  # <ref> steckt (A für das laufende Release, B z. B. schon an upstream main für das nächste); passt keiner, der erste.
  branches=$(echo "$rest" | grep -oE 'branch=[^ ]+' | cut -d= -f2 | tr , ' ' || true)
  i=0
  for b in $branches; do
    i=$((i + 1))
    git fetch -q "https://github.com/$FORK.git" "+$b:fix-$p-$i"
    if [ $i -eq 1 ] || git merge-base --is-ancestor "$(git merge-base "fix-$p-$i" origin/main)" "$ref"; then
      src="fix-$p-$i"
    fi
  done
  # Zweigt der PR von einem upstream-Stand ab, der neuer ist als <ref> (z. B. von main nach dem Release), brächte ein Merge
  # fremde, noch unveröffentlichte main-Commits mit (auch per Squash übernommene PRs ein zweites Mal). Dann nur die
  # eigenen Commits des PRs übernehmen.
  base=$(git merge-base "$src" origin/main)
  if git merge-base --is-ancestor "$base" "$ref"; then how=merge; else how=pick; fi
  if [ "$dry" = "--dry-run" ]; then
    echo "PR #$p ($src $(git rev-parse --short "$src"), $how) würde eingebaut"; applied="$applied #$p"; continue
  fi
  if [ $how = merge ]; then
    if ! git merge -q --no-ff --no-edit -m "oidc-image: $ref + PR #$p" "$src"; then
      echo "::error::Merge-Konflikt bei PR #$p ($src) auf $ref. Nichts veröffentlicht."; git merge --abort; exit 1
    fi
    echo "PR #$p ($src $(git rev-parse --short "$src")) zusammengeführt"
  else
    commits=$(git rev-list --reverse --no-merges "$base..$src")
    # shellcheck disable=SC2086
    if ! git cherry-pick -x $commits >/dev/null; then
      echo "::error::Konflikt beim Übernehmen der Commits von PR #$p ($src) auf $ref. Nichts veröffentlicht."
      git cherry-pick --abort; exit 1
    fi
    echo "PR #$p ($src $(git rev-parse --short "$src")): $(echo $commits | wc -w | tr -d ' ') eigene Commits übernommen" \
      "(zweigt von upstream ${base:0:10} nach $ref ab)"
  fi
  applied="$applied #$p"
done < "$list"
echo "Eingebaut:${applied:- keine}"
[ -n "${GITHUB_OUTPUT:-}" ] && echo "applied=${applied# }" >> "$GITHUB_OUTPUT"
exit 0
