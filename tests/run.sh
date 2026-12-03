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

# --- Quotas partagés : le relevé le plus récent l'emporte, même plus bas ---
rl_reset=$(( EPOCHSECONDS + 200000 )) rl_reset5=$(( EPOCHSECONDS + 3600 ))
# Fins de cache de prompt (TTL 1 h) : dernière réponse API il y a 9 h 20 ou 10 min.
api_old=$(( EPOCHSECONDS - 30000 )) api_new=$(( EPOCHSECONDS + 3000 ))
rl_clear() { rm -rf "$XDG_CACHE_HOME"/claude-statusline/{rate-limits,sessions}*; }
week() { # week SESSION Q FIN_DU_CACHE [Q_5H] : % du bloc 7d (forme courte) dans REPLY
  local json
  json=$(jq --arg s "$1" --argjson q "$2" --argjson r "$rl_reset" --argjson e "$3" \
            --arg q5 "${4:-}" --argjson r5 "$rl_reset5" '
      .session_id = $s
    | .rate_limits = {seven_day: {used_percentage: $q, resets_at: $r}}
    | if $q5 != "" then .rate_limits.five_hour = {used_percentage: ($q5 | tonumber), resets_at: $r5} else . end
    | .prompt_cache.expires_at = $e' tests/fixtures/quotas.json)
  strip "$(CLAUDE_STATUSLINE_FORMAT=blocks bash statusline.sh <<<"$json" | awk -F'\t' '$1 == "7d" { print $3 }')"
  [[ $REPLY =~ [0-9]+% ]] && REPLY=${BASH_REMATCH[0]}
}

# Reset offert : Q retombe à 0 sans que resets_at change, et une session sans
# réponse API depuis renvoie encore l'ancien Q à chaque rafraîchissement.
rl_clear
week a1 99 "$api_old"; check_eq "reset offert : avant" 99% "$REPLY"
week b2 0 "$api_new";  check_eq "reset offert : après" 0% "$REPLY"
week a1 99 "$api_old"; check_eq "reset offert : session inactive" 0% "$REPLY"

# Cache écrit par une version sans heure de relevé (3 champs).
rl_clear
printf 'seven_day 99 %s\n' "$rl_reset" >"$XDG_CACHE_HOME/claude-statusline/rate-limits"
week b2 0 "$api_new"; check_eq "reset offert : ancien cache" 0% "$REPLY"

# Claude Code retire une fenêtre dès sa fin passée, sans réponse API : pas un
# nouveau relevé pour l'autre fenêtre de la session.
rl_clear
week a1 99 "$api_old" 30; week b2 0 "$api_new"
week a1 99 "$api_old";    check_eq "reset offert : fenêtre 5h retirée" 0% "$REPLY"

# Consommation vue par une session sans réponse de son propre fil (sous-agents) :
# son relevé qui change est plus récent que celui, inchangé, d'une autre session.
rl_clear
week a1 40 "$api_old"; week b2 45 "$api_new"; check_eq "relevé le plus récent" 45% "$REPLY"
week a1 55 "$api_old"; check_eq "relevé qui change" 55% "$REPLY"
week b2 45 "$api_new"; check_eq "relevé inchangé" 55% "$REPLY"

[ "$fail" = 0 ] && echo OK
exit "$fail"
