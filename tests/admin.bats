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
  assert_equal "$(tail -n 5 "$PAGES_USERS_FILE")" "$(printf '  mia = {\n    key = "%s";\n    anubis = true;\n  };\n}' "$(jq -r .key "$PAGES_REQUESTS/mia.approved")")"
  [[ -f $PAGES_REQUESTS/mia.approved && ! -e $PAGES_REQUESTS/mia.json ]]
}

@test "approve without e-mail drops the request" {
  request tom
  run pages approve tom
  assert_success
  assert_output --partial "no e-mail on file, tell tom yourself"
  grep -qx "  tom = {" "$PAGES_USERS_FILE"
  run grep -c anubis "$PAGES_USERS_FILE"
  assert_output 0
  [[ ! -e $PAGES_REQUESTS/tom.json && ! -e $PAGES_REQUESTS/tom.approved ]]
}

@test "approve refuses known people, missing requests and odd keys" {
  run pages approve lukas
  assert_failure 1
  assert_output "lukas is already in $PAGES_USERS_FILE."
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

@test "rekey replaces the key of a person and keeps the other lines" {
  sed -i 's/^  };$/    anubis = true;\n  };/' "$PAGES_USERS_FILE"
  run pages rekey lukas "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSxHKSxJJ3CORDvJ2yyJSIRozCWfA/G3bpTS/4Lmzn9 lukas@pages"
  assert_success
  assert_output "Replaced the key of lukas in $PAGES_USERS_FILE; commit and deploy."
  grep -qxF '    key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSxHKSxJJ3CORDvJ2yyJSIRozCWfA/G3bpTS/4Lmzn9 lukas@pages";' "$PAGES_USERS_FILE"
  run grep -q AAAAIGs8 "$PAGES_USERS_FILE"
  assert_failure
  grep -qxF '    anubis = true;' "$PAGES_USERS_FILE"
}

@test "rekey reads a .pub file" {
  echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSxHKSxJJ3CORDvJ2yyJSIRozCWfA/G3bpTS/4Lmzn9 lukas@pages" >"$BATS_TEST_TMPDIR/pages.pub"
  run pages rekey lukas "$BATS_TEST_TMPDIR/pages.pub"
  assert_success
  grep -q "lukas@pages" "$PAGES_USERS_FILE"
}

@test "rekey refuses unknown people and bad keys" {
  run pages rekey anna "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSxHKSxJJ3CORDvJ2yyJSIRozCWfA/G3bpTS/4Lmzn9"
  assert_failure 1
  assert_output "anna is not in $PAGES_USERS_FILE."
  run pages rekey lukas "ssh-rsa AAAAB3"
  assert_failure 1
  assert_output "The key looks wrong: ssh-rsa AAAAB3"
}

@test "rekey needs the admin setup" {
  unset PAGES_ADMIN_HOST
  run pages rekey lukas "ssh-ed25519 AAAA"
  assert_failure 2
}
