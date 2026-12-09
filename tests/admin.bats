#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2034

load helpers/admin

@test "requests lists open requests" {
  run pages requests
  assert_success
  assert_output "No open requests."
  request mia mia@example.com true
  TZ=UTC run pages requests
  assert_success
  assert_line --index 0 "mia  08.12.2025 12:00  <mia@example.com>  [Anubis]"
  assert_line --index 1 --regexp '^  ssh-ed25519 [A-Za-z0-9+/]+ mia@laptop$'
  assert_line --index 2 "  Hallo"
  assert_line --index 3 "  zweite Zeile"
}

@test "approve adds the person and keeps the request for the welcome mail" {
  request mia mia@example.com true
  run pages approve mia
  assert_success
  assert_output "Added mia to $PAGES_USERS_FILE; commit and deploy, then mia gets an e-mail."
  assert_equal "$(jq -c .mia "$PAGES_USERS_FILE")" "$(jq -c "{key, anubis: true}" "$PAGES_REQUESTS/mia.approved")"
  assert_equal "$(jq -r "keys_unsorted[]" "$PAGES_USERS_FILE" | tr "\n" " ")" "olivia mia "
  [[ -f $PAGES_REQUESTS/mia.approved && ! -e $PAGES_REQUESTS/mia.json ]]
}

@test "approve without e-mail drops the request" {
  request tom
  run pages approve tom
  assert_success
  assert_output --partial "no e-mail on file, tell tom yourself"
  run jq -r ".tom | keys_unsorted | join(\",\")" "$PAGES_USERS_FILE"
  assert_output key
  [[ ! -e $PAGES_REQUESTS/tom.json && ! -e $PAGES_REQUESTS/tom.approved ]]
}

@test "approve refuses known people, missing requests and odd keys" {
  run pages approve olivia
  assert_failure 1
  assert_output "olivia is already in $PAGES_USERS_FILE."
  run pages approve nobody
  assert_failure 1
  assert_output --partial "No request from nobody."
  request eve
  jq '.key = "ssh-rsa AAAA eve"' "$PAGES_REQUESTS/eve.json" >"$BATS_TEST_TMPDIR/eve.json"
  mv "$BATS_TEST_TMPDIR/eve.json" "$PAGES_REQUESTS/eve.json"
  run pages approve eve
  assert_failure 1
  assert_output "The key of eve looks wrong: ssh-rsa AAAA eve"
  run pages approve 'Eve;rm'
  assert_failure 1
  assert_output "Invalid person 'Eve;rm'."
}

@test "reject deletes the request" {
  request mia
  run pages reject mia
  assert_success
  assert_output "Rejected mia."
  [[ ! -e $PAGES_REQUESTS/mia.json ]]
  run pages reject mia
  assert_failure 1
  assert_output --partial "No request from mia."
}

@test "rekey replaces the key of a person and keeps the other fields" {
  run pages rekey olivia "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSxHKSxJJ3CORDvJ2yyJSIRozCWfA/G3bpTS/4Lmzn9 olivia@pages"
  assert_success
  assert_output "Replaced the key of olivia in $PAGES_USERS_FILE; commit and deploy."
  run jq -c .olivia "$PAGES_USERS_FILE"
  assert_output '{"key":"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSxHKSxJJ3CORDvJ2yyJSIRozCWfA/G3bpTS/4Lmzn9 olivia@pages","internal":true}'
}

@test "approve and rekey refuse a users file that is not a JSON object" {
  echo '{ olivia = { }; }' >"$PAGES_USERS_FILE"
  run pages rekey olivia "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSxHKSxJJ3CORDvJ2yyJSIRozCWfA/G3bpTS/4Lmzn9"
  assert_failure 1
  assert_output --partial "$PAGES_USERS_FILE is not valid JSON"
  echo '[]' >"$PAGES_USERS_FILE"
  request mia mia@example.com
  run pages approve mia
  assert_failure 1
  assert_output "$PAGES_USERS_FILE is not a JSON object."
  [[ -f $PAGES_REQUESTS/mia.json ]]
}

@test "rekey reads a .pub file" {
  echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSxHKSxJJ3CORDvJ2yyJSIRozCWfA/G3bpTS/4Lmzn9 olivia@pages" >"$BATS_TEST_TMPDIR/pages.pub"
  run pages rekey olivia "$BATS_TEST_TMPDIR/pages.pub"
  assert_success
  grep -q "olivia@pages" "$PAGES_USERS_FILE"
}

@test "rekey refuses unknown people and bad keys" {
  run pages rekey anna "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSxHKSxJJ3CORDvJ2yyJSIRozCWfA/G3bpTS/4Lmzn9"
  assert_failure 1
  assert_output "anna is not in $PAGES_USERS_FILE."
  run pages rekey olivia "ssh-rsa AAAAB3"
  assert_failure 1
  assert_output "The key looks wrong: ssh-rsa AAAAB3"
}

@test "rekey needs the admin setup" {
  unset PAGES_ADMIN_HOST
  run pages rekey olivia "ssh-ed25519 AAAA"
  assert_failure 2
}
