# shellcheck shell=bash disable=SC2016

set -euo pipefail
: "${users:?}" "${server:?}" "${key_regex:?}" "${default_quota:?}" "${default_max_file:?}" "${internal_from:?}"

account=${1-}
person=${account#pages-}
[[ $account == pages-* && $person =~ ^[a-z][a-z0-9]{1,19}$ && -f $users ]] || exit 0

jq -r --arg p "$person" --arg re "^(${key_regex})$" --arg server "$server" \
  --arg dq "$default_quota" --arg df "$default_max_file" --arg from "$internal_from" '
  .[$p] // empty
  | select(type == "object" and (.key | type) == "string" and (.key | test($re)))
  | ((.quota // $dq) | tostring) as $quota
  | ((.maxFile // $df) | tostring) as $max
  | select(($quota | test("^[0-9]+$")) and ($max | test("^[0-9]+$")))
  | (.anubis == true) as $anubis
  | (.internal == true) as $internal
  | "restrict,"
    + (if $internal then "from=\"\($from)\"," else "" end)
    + "command=\"\($server) \($p) \($quota) \($max) \($anubis) \($internal)\" "
    + .key
' "$users"
