# shellcheck shell=bash disable=SC2034

load helpers/e2e

KEY_REGEX_FILE=$BATS_TEST_DIRNAME/../server/key.regex

setup() {
  setup_e2e
  export PAGES_ADMIN_HOST=admin-test
  REQUESTS=$BATS_TEST_TMPDIR/homelab/requests
  USERS=$BATS_TEST_TMPDIR/homelab/users.json
  mkdir -p "$REQUESTS"
  cat >"$USERS" <<'JSON'
{
  "olivia": {
    "key": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGs8uZ5mRWSY1oBUFdjWw2zcYyjuIAeTYHKyFj0DBfHQ olivia",
    "internal": true
  }
}
JSON
  {
    echo "#!$(command -v bash)"
    printf 'export users=%q requests=%q key_regex=%q\n' "$USERS" "$REQUESTS" "$(<"$KEY_REGEX_FILE")"
    printf 'exec bash %q "$@"\n' "$BATS_TEST_DIRNAME/../server/pages-admin.sh"
  } >"$BATS_TEST_TMPDIR/bin/pages-admin"
  {
    echo "#!$(command -v bash)"
    printf 'export users=%q server=/srv/pages-server key_regex=%q default_quota=100 default_max_file=20 internal_from=10.0.0.0/8\n' "$USERS" "$(<"$KEY_REGEX_FILE")"
    printf 'exec bash %q "$@"\n' "$BATS_TEST_DIRNAME/../server/pages-keys.sh"
  } >"$BATS_TEST_TMPDIR/bin/pages-keys"
  chmod +x "$BATS_TEST_TMPDIR/bin/pages-admin" "$BATS_TEST_TMPDIR/bin/pages-keys"
}

request() {
  local person=$1 email=${2-} anubis=${3:-false}
  jq -n --arg name "$person" --arg email "$email" --argjson anubis "$anubis" '{
    name: $name,
    key: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIL0QjKmPPHT2W4Sr9Ib9w1k0Zg4lIhC5h7y4dCAwk6bS \($name)@laptop",
    email: $email,
    message: "Hallo\nzweite Zeile",
    anubis: $anubis,
    time: 1765195200
  }' >"$REQUESTS/$person.json"
}
