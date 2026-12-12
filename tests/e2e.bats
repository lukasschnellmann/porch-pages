#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2034

load helpers/e2e

@test "deploy puts the site live without hidden files" {
  run pages deploy blog "$site"
  assert_success
  assert_line "Live: https://blog.pages.test/"
  assert_equal "$(tree "$people/anna/blog/live")" $'./css/style.css\n./index.html'
  assert_link "$names/blog" "../users/anna/blog"
}

@test "a second deploy replaces the site and drops removed files" {
  pages deploy blog "$site"
  rm "$site/css/style.css"
  echo '<h1>v2</h1>' >"$site/index.html"
  run pages deploy blog "$site"
  assert_success
  assert_equal "$(tree "$people/anna/blog/live")" "./index.html"
  assert_equal "$(cat "$people/anna/blog/live/index.html")" "<h1>v2</h1>"
}

@test "a single html file becomes index.html" {
  echo '<p>one</p>' >"$BATS_TEST_TMPDIR/one.html"
  run pages deploy blog "$BATS_TEST_TMPDIR/one.html"
  assert_success
  assert_equal "$(tree "$people/anna/blog/live")" "./index.html"
}

@test "preview, rotate, then release after confirmation" {
  run pages preview blog "$site"
  assert_success
  assert_line --regexp '^Preview: https://[a-z2-7]{26}\.preview\.pages\.test/$'
  local first=${lines[-2]}
  [[ ! -e $people/anna/blog/live/index.html ]]

  run pages rotate blog
  assert_success
  refute_line "$first"

  answer y
  run pages release blog
  assert_success
  assert_line "These changes will go live at https://blog.pages.test/:"
  assert_line "Live: https://blog.pages.test/"
  assert_equal "$(tree "$people/anna/blog/live")" $'./css/style.css\n./index.html'
}

@test "internal sites need an internal account" {
  run pages deploy --internal notes "$site"
  assert_failure 1
  assert_output "This account cannot publish internal sites."
  export E2E_INTERNAL=true
  run pages preview --internal notes "$site"
  assert_success
  assert_line --regexp '^Preview: https://[a-z2-7]{26}\.preview\.home\.test/$'
  answer y
  run pages release --internal notes
  assert_success
  assert_line "Live: https://notes.home.test/"
  assert_equal "$(tree "$sites/anna/notes/live")" $'./css/style.css\n./index.html'
  run pages list
  assert_line --regexp '^notes +internal '
}

@test "a name someone else has only shows the server's message" {
  E2E_PERSON=bob pages deploy blog "$site"
  run pages deploy blog "$site"
  assert_failure 1
  assert_output "'blog' is taken by someone else."
}

@test "files above the person's limit are refused before uploading" {
  E2E_MAX_FILE=1
  head -c 2000000 /dev/zero >"$site/big.bin"
  run pages deploy blog "$site"
  assert_failure 1
  assert_output --partial "Files larger than 1 MiB are not accepted:"
  [[ ! -e $people/anna/blog/live/index.html ]]
}

@test "list and remove" {
  pages deploy blog "$site"
  run pages list
  assert_success
  assert_line --index 1 --regexp '^blog +public +[0-9.]+ [0-9:]+ +[^ ]+ +https://blog\.pages\.test/ +-$'
  answer y
  run pages remove blog
  assert_success
  [[ ! -e $people/anna/blog && ! -L $names/blog ]]
}

@test "long and unicode paths arrive unchanged" {
  local deep=$site/abschnitt-mit-einem-langen-namen/unterordner-mit-noch-einem-langen-namen/und-noch-tiefer-hinein
  local long
  long=$(printf 'x%.0s' {1..120})
  mkdir -p "$deep" "$site/$long"
  echo a >"$deep/datei-mit-einem-ziemlich-langen-namen-damit-es-nicht-in-hundert-zeichen-passt.html"
  echo b >"$site/$long/$(printf 'y%.0s' {1..110}).html"
  echo c >"$site/grüsse äöü.html"
  run pages deploy blog "$site"
  assert_success
  assert_equal "$(tree "$people/anna/blog/live")" "$(tree "$site" | grep -v '/\.')"
  assert_equal "$(cat "$people/anna/blog/live/grüsse äöü.html")" c
}
