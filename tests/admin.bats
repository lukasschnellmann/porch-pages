#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2034

load helpers/admin

NEW_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSxHKSxJJ3CORDvJ2yyJSIRozCWfA/G3bpTS/4Lmzn9 olivia@pages"

@test "requests lists open requests" {
  run pages requests
  assert_success
  assert_output "No open requests."
  request mia mia@example.com true
  request tom
  TZ=UTC run pages requests
  assert_success
  assert_line --index 0 "mia  08.12.2025 12:00  <mia@example.com>  [Anubis]"
  assert_line --index 1 --regexp '^  ssh-ed25519 [A-Za-z0-9+/]+ mia@laptop$'
  assert_line --index 2 "  Hallo"
  assert_line --index 3 "  zweite Zeile"
  assert_line --index 4 "tom  08.12.2025 12:00"
}

@test "approve adds the person right away and keeps the request for the welcome mail" {
  request mia mia@example.com true
  run pages approve mia
  assert_success
  assert_output "Approved mia; the account is ready in a moment, then mia gets an e-mail."
  assert_equal "$(jq -c .mia "$USERS")" "$(jq -c "{key, anubis: true}" "$REQUESTS/mia.approved")"
  assert_equal "$(jq -r "keys_unsorted | join(\" \")" "$USERS")" "olivia mia"
  [[ -f $REQUESTS/mia.approved && ! -e $REQUESTS/mia.json ]]
}

@test "approve without e-mail drops the request" {
  request tom
  run pages approve tom
  assert_success
  assert_output --partial "no e-mail on file, tell tom yourself"
  run jq -c .tom "$USERS"
  assert_output "$(jq -c '{key: .olivia.key}' "$USERS" | sed 's/AAAAIGs8uZ5mRWSY1oBUFdjWw2zcYyjuIAeTYHKyFj0DBfHQ olivia/AAAAIL0QjKmPPHT2W4Sr9Ib9w1k0Zg4lIhC5h7y4dCAwk6bS tom@laptop/')"
  [[ ! -e $REQUESTS/tom.json && ! -e $REQUESTS/tom.approved ]]
}

@test "approve refuses known people, missing requests and odd keys" {
  run pages approve olivia
  assert_failure 1
  assert_output "olivia already has access."
  run pages approve nobody
  assert_failure 1
  assert_output "No request from nobody."
  request eve
  jq '.key = "ssh-rsa AAAA eve"' "$REQUESTS/eve.json" >"$BATS_TEST_TMPDIR/eve.json"
  mv "$BATS_TEST_TMPDIR/eve.json" "$REQUESTS/eve.json"
  run pages approve eve
  assert_failure 1
  assert_output "The key of eve looks wrong: ssh-rsa AAAA eve"
  run pages approve 'Eve;rm'
  assert_failure 1
  assert_output "Invalid person 'Eve;rm'."
  [[ $(jq -r 'keys | join(" ")' "$USERS") == olivia ]]
}

@test "approve refuses a users file that is not a JSON object" {
  echo '[]' >"$USERS"
  request mia mia@example.com
  run pages approve mia
  assert_failure 1
  assert_output "$USERS is not a JSON object."
  [[ -f $REQUESTS/mia.json ]]
}

@test "reject deletes the request" {
  request mia
  run pages reject mia
  assert_success
  assert_output "Rejected mia."
  [[ ! -e $REQUESTS/mia.json ]]
  run pages reject mia
  assert_failure 1
  assert_output "No request from mia."
}

@test "rekey replaces the key and keeps the other fields" {
  run pages rekey olivia "$NEW_KEY"
  assert_success
  assert_output "Replaced the key of olivia; it works right away."
  run jq -c .olivia "$USERS"
  assert_output "{\"key\":\"$NEW_KEY\",\"internal\":true}"
}

@test "rekey reads a .pub file" {
  echo "$NEW_KEY" >"$BATS_TEST_TMPDIR/pages.pub"
  run pages rekey olivia "$BATS_TEST_TMPDIR/pages.pub"
  assert_success
  [[ $(jq -r .olivia.key "$USERS") == "$NEW_KEY" ]]
}

@test "rekey refuses unknown people and bad keys" {
  run pages rekey anna "$NEW_KEY"
  assert_failure 1
  assert_output "anna has no access."
  run pages rekey olivia "ssh-rsa AAAAB3"
  assert_failure 1
  assert_output "The key looks wrong: ssh-rsa AAAAB3"
}

@test "revoke asks first, then removes the person" {
  answer n
  run pages revoke olivia
  assert_failure 1
  assert_output --partial "Aborted, nothing changed."
  [[ $(jq -r 'keys | join(" ")' "$USERS") == olivia ]]
  answer y
  run pages revoke olivia
  assert_success
  assert_output --partial "Revoked olivia; the account, its sites and previews are deleted in a moment."
  [[ $(jq -c . "$USERS") == "{}" ]]
  run pages revoke olivia
  assert_failure 1
  assert_output --partial "olivia has no access."
}

@test "admin commands need the admin setup" {
  unset PAGES_ADMIN_HOST
  for command in "rekey olivia $NEW_KEY" "revoke olivia" "approve mia" "reject mia"; do
    # shellcheck disable=SC2086
    run pages $command
    assert_failure 2
  done
}

@test "pages-keys prints the forced command of an account from the users file" {
  run pages-keys pages-olivia
  assert_success
  assert_output "restrict,from=\"10.0.0.0/8\",command=\"/srv/pages-server olivia 100 20 false true\" $(jq -r .olivia.key "$USERS")"
  jq '.mia = {key: .olivia.key, quota: 50, anubis: true}' "$USERS" >"$USERS.new" && mv "$USERS.new" "$USERS"
  run pages-keys pages-mia
  assert_output --regexp '^restrict,command="/srv/pages-server mia 50 20 true false" ssh-ed25519 '
}

@test "pages-keys prints nothing for other accounts and unsafe entries" {
  for account in olivia pages-nobody root 'pages-../x'; do
    run pages-keys "$account"
    assert_success
    assert_output ""
  done
  jq '.eve = {key: "ssh-ed25519 AAAA eve\nssh-ed25519 BBBB evil"} | .tom = {key: .olivia.key, quota: "1 x"} | .ann = {key: (.olivia.key + "\" ,command=\"sh")}' "$USERS" >"$USERS.new" && mv "$USERS.new" "$USERS"
  for account in pages-eve pages-tom pages-ann; do
    run pages-keys "$account"
    assert_success
    assert_output ""
  done
}
