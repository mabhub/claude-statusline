#!/usr/bin/env bash
# Tests de statusline.sh sur des entrées JSON fixes.
# Usage : bash tests/run.sh
set -u
cd "$(dirname "$0")/.." || exit 1
export LC_ALL=C.UTF-8

# Environnement isolé : pas de compte, pas de cache ni de réglages réels, thème
# fixe (pas de gsettings), version publiée déjà en cache (pas de npm).
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
export CLAUDE_CONFIG_DIR=$TMP/claude XDG_CACHE_HOME=$TMP/cache XDG_CONFIG_HOME=$TMP/config
export CLAUDE_STATUSLINE_THEME=light
mkdir -p "$CLAUDE_CONFIG_DIR" "$XDG_CACHE_HOME/claude-statusline" "$XDG_CONFIG_HOME"
echo 2.1.319 >"$XDG_CACHE_HOME/claude-statusline/latest-version"
unset CLAUDE_STATUSLINE_BLOCKS CLAUDE_STATUSLINE_COMPACT CLAUDE_STATUSLINE_FORMAT \
      CLAUDE_STATUSLINE_ACCOUNT CLAUDE_STATUSLINE_PROJECTS_DIRS CLAUDE_STATUSLINE_PROJECTS_ICON

# Fixtures avec des échéances relatives à maintenant : quotas en cours, cache chaud.
basic=$(cat tests/fixtures/basic.json)
quotas=$(jq --argjson now "$EPOCHSECONDS" '
    .rate_limits.five_hour.resets_at = $now + 3600
  | .rate_limits.seven_day.resets_at = $now + 200000
  | .prompt_cache.expires_at = $now + 3000' tests/fixtures/quotas.json)

# Version de référence : statusline.sh tel que commité.
git show HEAD:statusline.sh >"$TMP/ref.sh"

fail=0
failed() { printf 'FAIL: %s\n' "$1"; fail=1; }
check_eq() { [ "$2" = "$3" ] || failed "$1 : attendu «$2», obtenu «$3»"; }

strip() { # strip TEXTE : met dans REPLY TEXTE sans séquences ANSI ni OSC 8
  REPLY=$(sed -E $'s/\x1b\\[[0-9;]*m//g; s/\x1b\\]8;;[^\x1b]*\x1b\\\\//g' <<<"$1")
}

# --- Non-régression : sortie par défaut identique à la version commitée ---
# Deux essais : une seconde qui change entre les deux appels peut tout décaler.
same_as_ref() { # same_as_ref NOM JSON
  local a b
  for _ in 1 2; do
    a=$(bash statusline.sh <<<"$2")
    b=$(bash "$TMP/ref.sh" <<<"$2")
    [ "$a" = "$b" ] && return
  done
  failed "$1 : sortie différente de HEAD"
}
same_as_ref "non-régression basic" "$basic"
same_as_ref "non-régression quotas" "$quotas"
CLAUDE_STATUSLINE_FORMAT=line CLAUDE_STATUSLINE_COMPACT=0 same_as_ref "non-régression réglages explicites" "$quotas"

# --- FORMAT=blocks, gabarit par défaut ---
out=$(CLAUDE_STATUSLINE_FORMAT=blocks bash statusline.sh <<<"$quotas")
mapfile -t lines <<<"$out"
names=''
for l in "${lines[@]}"; do names+="${l%%$'\t'*} "; done
check_eq "blocs : un mot du gabarit par ligne" \
  'dir | model context cache | 5h 7d | cost | version | account ' "$names"
for l in "${lines[@]}"; do
  [[ $l == '|' ]] && continue
  IFS=$'\t' read -r name full short <<<"$l"
  n=$(tr -cd '\t' <<<"$l" | wc -c)
  check_eq "blocs : 3 champs pour $name" 2 "$n"
  case $name in
    context)
      [ -n "$full" ] || failed "blocs : context sans forme normale"
      strip "$short"
      check_eq "blocs : contexte court sur 5 cases" 5 "${#REPLY}"
      ;;
    model)
      strip "$short"
      [[ $REPLY == Opus* ]] || failed "blocs : modèle court «$REPLY»"
      check_eq "blocs : modèle court" 'Opus h' "$REPLY"
      ;;
    account)
      check_eq "blocs : compte vide" '' "$full$short"
      ;;
  esac
  [[ $l != *' | '* ]] || failed "blocs : séparateur dans «$name»"
done

# --- COMPACT=1 : même ligne, plus courte ---
strip "$(bash statusline.sh <<<"$quotas")"
long=${#REPLY}
strip "$(CLAUDE_STATUSLINE_COMPACT=1 bash statusline.sh <<<"$quotas")"
(( ${#REPLY} < long )) || failed "compact : ${#REPLY} caractères, pas moins que $long"
[[ $REPLY == *'Opus h'* ]] || failed "compact : modèle court absent de «$REPLY»"

# --- Gabarit personnalisé ---
out=$(CLAUDE_STATUSLINE_BLOCKS='model | cost' CLAUDE_STATUSLINE_FORMAT=blocks bash statusline.sh <<<"$basic")
mapfile -t lines <<<"$out"
check_eq "gabarit personnalisé : 3 lignes" 3 "${#lines[@]}"
check_eq "gabarit personnalisé : séparateur" "|" "${lines[1]:-}"

# --- Réglages lus dans le fichier de config ---
mkdir -p "$XDG_CONFIG_HOME/claude-statusline"
printf 'CLAUDE_STATUSLINE_FORMAT=blocks\nCLAUDE_STATUSLINE_BLOCKS="model"\n' \
  >"$XDG_CONFIG_HOME/claude-statusline/config"
out=$(bash statusline.sh <<<"$basic")
check_eq "config : FORMAT lu" model "${out%%$'\t'*}"
rm "$XDG_CONFIG_HOME/claude-statusline/config"

[ "$fail" = 0 ] && echo OK
exit "$fail"
