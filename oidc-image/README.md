# oidc-image

Automatisierung im Fork: `.github/workflows/oidc-image.yml` baut zu jedem neuen Remux-Release ein Image
„Release + PRs aus `prs.txt`“ und veröffentlicht es als `ghcr.io/trident6355/remux:<version>-oidc` und `:oidc`.
Schlägt etwas fehl (Konflikt, ohne Merge geschlossener PR, Test, Start), wird nichts veröffentlicht.
Von Hand: Actions → „Remux mit OIDC bauen“ → Run workflow (optional Version, „force“).
Remux' eigene Workflows bleiben im Zweig; „Nightly“ (einziger mit Zeitplan) ist im Fork deaktiviert.

Welche PRs eingebaut werden, entscheidet `merge-prs.sh` (vom Workflow aufgerufen, liegt hier im Zweig und lässt sich
daher ohne Workflow-Upload ändern). Ein PR entfällt, sobald er im Release steckt: PR-Kopf im Release, oder laut GitHub
gemergt und Merge-Commit im Release (erkennt auch Squash/Rebase), oder ohne API-Antwort/bei Schließen ohne Merge
inhaltlich enthalten (`git cherry`, `patch-id`). Gemergt, aber noch in keinem Release, wird weiter eingebaut.
Probelauf ohne Merge in einem Klon von lostb1t/remux: `merge-prs.sh origin/main prs.txt --dry-run`.
