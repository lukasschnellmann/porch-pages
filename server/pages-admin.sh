# shellcheck shell=bash disable=SC2016

set -euo pipefail
shopt -s nullglob
: "${users:?}" "${requests:?}" "${key_regex:?}"

fail() {
  echo "$1" >&2
  exit 1
}

person() {
  [[ ${1-} =~ ^[a-z][a-z0-9]{1,19}$ ]] || fail "Invalid name '${1-}'."
}

valid_key() {
  [[ $1 =~ ^${key_regex}$ ]]
}

known() {
  jq -e --arg p "$1" 'has($p)' "$users" >/dev/null
}

change() {
  local tmp
  tmp=$(mktemp "$users.XXXXXX")
  if ! jq "$@" "$users" >"$tmp"; then
    rm -f "$tmp"
    fail "Cannot change $users."
  fi
  chmod 0664 "$tmp"
  mv -f "$tmp" "$users"
}

locked() {
  exec 9>"$users.lock"
  flock 9
  [[ -f $users ]] || echo '{}' >"$users"
  jq -e 'type == "object"' "$users" >/dev/null 2>&1 || fail "$users is not a JSON object."
}

command=${1-}
shift || true

case $command in
  requests)
    [[ $# -eq 0 ]] || fail "Usage: pages-admin requests"
    for file in "$requests"/*.json; do
      cat "$file"
      echo
    done
    ;;
  approve)
    [[ $# -eq 1 ]] || fail "Usage: pages-admin approve <person>"
    person "$1"
    locked
    ! known "$1" || fail "$1 already has access."
    request=$requests/$1.json
    [[ -f $request ]] || fail "No request from $1."
    key=$(jq -r '.key | strings' "$request" 2>/dev/null) || fail "The request of $1 is not valid JSON."
    valid_key "$key" || fail "The key of $1 looks wrong: $key"
    anubis=$(jq '.anubis == true' "$request")
    change --arg p "$1" --arg key "$key" --argjson anubis "$anubis" \
      '.[$p] = ({key: $key} + (if $anubis then {anubis: true} else {} end))'
    if [[ -n $(jq -r '.email // empty' "$request") ]]; then
      mv -f "$request" "$requests/$1.approved"
      echo "Approved $1; the account is ready in a moment, then $1 gets an e-mail."
    else
      rm -f "$request"
      echo "Approved $1; the account is ready in a moment (no e-mail on file, tell $1 yourself)."
    fi
    ;;
  reject)
    [[ $# -eq 1 ]] || fail "Usage: pages-admin reject <person>"
    person "$1"
    rm "$requests/$1.json" 2>/dev/null || fail "No request from $1."
    echo "Rejected $1."
    ;;
  rekey)
    [[ $# -eq 1 ]] || fail "Usage: pages-admin rekey <person> (key on stdin)"
    person "$1"
    IFS= read -r key || true
    valid_key "$key" || fail "The key looks wrong: $key"
    locked
    known "$1" || fail "$1 has no access."
    change --arg p "$1" --arg key "$key" '.[$p].key = $key'
    echo "Replaced the key of $1; it works right away."
    ;;
  revoke)
    [[ $# -eq 1 ]] || fail "Usage: pages-admin revoke <person>"
    person "$1"
    locked
    known "$1" || fail "$1 has no access."
    change --arg p "$1" 'del(.[$p])'
    echo "Revoked $1; the account, its sites and previews are deleted in a moment."
    ;;
  *)
    fail "Usage: pages-admin requests|approve|reject|rekey|revoke"
    ;;
esac
