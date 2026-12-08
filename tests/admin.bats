#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2034

load helpers/admin

@test "the admin deploys internal sites by default" {
  run pages deploy blog "$site"
  assert_success
  assert_line "Live (internal): https://blog.home.test/"
  assert_equal "$(tree "$PAGES_SITES/blog/live")" $'./css/style.css\n./index.html'
  [[ ! -e $people/anna/blog ]]
}

@test "names of homelab services are refused" {
  run pages deploy grafana "$site"
  assert_failure 1
  assert_output "'grafana' is taken by a homelab service."
  [[ ! -e $PAGES_SITES/grafana ]]
}

@test "internal preview, release and the preview rule" {
  run pages deploy --staging blog "$site"
  assert_success
  assert_line --regexp '^Preview: https://static\.test/[a-z2-7]{26}/$'
  local id=${lines[-2]#Preview: https://static.test/}
  assert_link "$PAGES_PREVIEWS/${id%/}" "../sites/blog/staging"

  run pages deploy blog "$site"
  assert_failure 1
  assert_output "'blog' has a preview; deploy with --staging, then 'pages release blog'."

  answer n
  run pages release blog
  assert_failure 1
  assert_line "These changes will go live at https://blog.home.test/:"
  [[ ! -e $PAGES_SITES/blog/live/index.html ]]

  answer y
  run pages release blog
  assert_success
  assert_line "Live (internal): https://blog.home.test/"
  assert_equal "$(tree "$PAGES_SITES/blog/live")" $'./css/style.css\n./index.html'
}

@test "internal named preview and rotate" {
  pages deploy --staging --named blog "$site"
  assert_link "$PAGES_PREVIEWS/blog" "../sites/blog/staging"
  run pages rotate blog
  assert_success
  assert_line --regexp '^Preview: https://static\.test/[a-z2-7]{26}/$'
  [[ ! -L $PAGES_PREVIEWS/blog ]]
  run pages rotate notes
  assert_failure 1
  assert_output "'notes' has no preview."
}

@test "list shows public and internal sites" {
  pages deploy blog "$site"
  pages deploy --public shop "$site"
  run pages ls
  assert_success
  assert_line --index 0 "Public (*.pages.test):"
  assert_line --index 2 --regexp '^shop +[0-9.]+ [0-9:]+ +[^ ]+ +https://shop\.pages\.test/ +-$'
  assert_line "Internal (*.home.test):"
  assert_line --regexp '^blog +[0-9.]+ [0-9:]+ +[^ ]+ +https://blog\.home\.test/ +-$'
}

@test "remove deletes an internal site with its preview" {
  pages deploy --staging blog "$site"
  answer y
  run pages remove blog
  assert_success
  [[ ! -e $PAGES_SITES/blog ]]
  assert_equal "$(find "$PAGES_PREVIEWS" -mindepth 1 | wc -l | tr -d ' ')" 0
  run pages remove blog
  assert_failure 1
  assert_output "No internal site named 'blog'."
}

@test "--public sends the admin to the own pages account" {
  run pages deploy --public blog "$site"
  assert_success
  assert_line "Live: https://blog.pages.test/"
  [[ -f $people/anna/blog/live/index.html && ! -e $PAGES_SITES/blog ]]
}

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

@test "a second internal deploy lists the changes and replaces the site" {
  run pages deploy blog "$site"
  assert_line --index 0 "  + css/style.css"
  assert_line --index 1 "  + index.html"
  rm "$site/css/style.css"
  echo '<h1>v2</h1>' >"$site/index.html"
  run pages deploy blog "$site"
  assert_success
  assert_output $'  - css/style.css\n  * index.html\nLive (internal): https://blog.home.test/'
  assert_equal "$(tree "$PAGES_SITES/blog/live")" "./index.html"
  assert_equal "$(stat -c %a "$PAGES_SITES/blog/live/index.html")" 644
  [[ ! -e $PAGES_SITES/blog/.live.new ]]
}
