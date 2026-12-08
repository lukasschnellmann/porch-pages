# shellcheck shell=bash

load helpers/e2e

setup() {
  setup_e2e
  export PAGES_ADMIN_HOST=admin-test PAGES_INTERNAL_DOMAIN=home.test
  homelab=$BATS_TEST_TMPDIR/homelab
  export PAGES_SITES=$homelab/sites PAGES_PREVIEWS=$homelab/static PAGES_RESERVED=$homelab/reserved
  export PAGES_REQUESTS=$homelab/requests PAGES_USERS_FILE=$BATS_TEST_TMPDIR/pages-users.nix
  mkdir -p "$PAGES_SITES" "$PAGES_PREVIEWS" "$PAGES_REQUESTS"
  printf '%s\n' jellyfin grafana >"$PAGES_RESERVED"
  cat >"$PAGES_USERS_FILE" <<'NIX'
{
  lukas = {
    key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGs8uZ5mRWSY1oBUFdjWw2zcYyjuIAeTYHKyFj0DBfHQ lukas";
  };
}
NIX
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
  }' >"$PAGES_REQUESTS/$person.json"
}
