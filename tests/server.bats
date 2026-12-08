#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2034

load helpers/server

@test "without a command the key explains itself" {
  run as anna
  assert_failure 1
  assert_output "This key only runs the pages commands; use the pages client."
}

@test "unknown commands are refused" {
  run as anna sh -c id
  assert_failure 1
  assert_output "Unknown command 'sh'."
}

@test "prepare claims a free name and prints the limit and URL" {
  run as anna prepare blog live
  assert_success
  assert_output "20 https://blog.pages.test/"
  assert_link "$names/blog" "../people/anna/blog"
  [[ -d $people/anna/blog/live ]]
  [[ ! -e $protected/blog ]]
}

@test "prepare again on an own name works" {
  as anna prepare blog live
  run as anna prepare blog live
  assert_success
}

@test "prepare refuses a name someone else claimed" {
  as bob prepare blog live
  run as anna prepare blog live
  assert_failure 1
  assert_output "'blog' is taken by someone else."
  [[ ! -e $people/anna/blog ]]
}

@test "prepare refuses invalid names and targets" {
  run as anna prepare ../bob live
  assert_failure 1
  assert_output --partial "Invalid name '../bob'"
  run as anna prepare blog public
  assert_failure 1
  assert_output "Target must be staging or live."
  run as anna prepare blog
  assert_failure 1
  assert_output --partial "Usage: prepare"
}

@test "prepare marks the site for Anubis when the person chose it" {
  anubis=true
  as anna prepare blog live
  [[ -f $protected/blog ]]
}

@test "a site with a preview only goes live through release" {
  site_with_staging anna blog
  run as anna prepare blog live
  assert_failure 1
  assert_output "'blog' has a preview; deploy with --staging, then 'pages release blog'."
}

@test "preview creates a random id and keeps it" {
  site_with_staging anna blog
  run as anna preview blog 0 0
  assert_success
  assert_output --regexp '^https://static\.test/[a-z2-7]{26}/$'
  local first=$output id
  id=${first#https://static.test/}
  assert_link "$previews/${id%/}" "../pages/people/anna/blog/staging"
  run as anna preview blog 0 0
  assert_output "$first"
}

@test "rotate replaces the preview id and drops the old one" {
  site_with_staging anna blog
  local first id
  first=$(as anna preview blog 0 0)
  run as anna preview blog 0 1
  assert_success
  refute_output "$first"
  id=${first#https://static.test/}
  [[ ! -e $previews/${id%/} && ! -L $previews/${id%/} ]]
  assert_equal "$(find "$previews" -mindepth 1 | wc -l | tr -d ' ')" 1
}

@test "a named preview uses the site name" {
  site_with_staging anna blog
  as anna preview blog 0 0
  run as anna preview blog 1 0
  assert_output "https://static.test/blog/"
  assert_equal "$(find "$previews" -mindepth 1 | wc -l | tr -d ' ')" 1
}

@test "a named preview cannot take an id in use" {
  ln -s ../pages/people/bob/other/staging "$previews/blog"
  site_with_staging anna blog
  run as anna preview blog 1 0
  assert_failure 1
  assert_output "The preview id 'blog' is taken."
  assert_link "$previews/blog" "../pages/people/bob/other/staging"
}

@test "preview needs an own site with a staging folder" {
  site_with_staging bob blog
  run as anna preview blog 0 0
  assert_failure 1
  assert_output "You have no site named 'blog'."
  as anna prepare notes live
  run as anna preview notes 0 0
  assert_failure 1
  assert_output "'notes' has no preview."
}

@test "diff lists what release would change and release applies it" {
  site_with_staging anna blog
  run as anna diff blog
  assert_success
  assert_output --partial "index.html"
  run as anna release blog
  assert_success
  assert_output "https://blog.pages.test/"
  assert_equal "$(cat "$people/anna/blog/live/index.html")" "<h1>blog</h1>"
  run as anna diff blog
  assert_output ""
}

@test "release removes files that are gone from the preview" {
  site_with_staging anna blog
  echo old >"$people/anna/blog/staging/old.html"
  as anna release blog
  rm "$people/anna/blog/staging/old.html"
  as anna release blog
  [[ ! -e $people/anna/blog/live/old.html ]]
}

@test "release and diff refuse sites without a preview or of others" {
  as anna prepare blog live
  run as anna release blog
  assert_failure 1
  assert_output "'blog' has no preview to release."
  run as bob diff blog
  assert_failure 1
  assert_output "You have no site named 'blog'."
}

@test "list shows own sites and the quota" {
  site_with_staging anna blog
  as anna release blog
  as anna preview blog 1 0
  as anna prepare notes staging
  as bob prepare other live
  run as anna list
  assert_success
  assert_line --index 0 --regexp $'^blog\t[0-9]{2}\\.[0-9]{2}\\.[0-9]{4} [0-9]{2}:[0-9]{2}\t[^\t]+\thttps://blog\\.pages\\.test/\thttps://static\\.test/blog/$'
  assert_line --index 1 $'notes\t-\t-\t-\t-'
  assert_line --index 2 --regexp $'^quota\t[^\t]+\t100 MiB$'
  refute_output --partial other
}

@test "remove deletes the site, its name, preview and marker" {
  anubis=true
  site_with_staging anna blog
  as anna preview blog 0 0
  run as anna remove blog
  assert_success
  [[ ! -e $people/anna/blog && ! -L $names/blog && ! -e $protected/blog ]]
  assert_equal "$(find "$previews" -mindepth 1 | wc -l | tr -d ' ')" 0
}

@test "remove refuses sites of others" {
  as bob prepare blog live
  run as anna remove blog
  assert_failure 1
  assert_output "You have no site named 'blog'."
  [[ -d $people/bob/blog ]]
}

@test "uploads go to rrsync with the size limit before the destination" {
  run as anna rsync --server -logDtpre.iLsfxCIvu --delete . blog/live/
  assert_success
  assert_equal "$(sed -n 1p "$BATS_TEST_TMPDIR/rrsync.called")" "-wo -munge $people/anna"
  assert_equal "$(sed -n 2p "$BATS_TEST_TMPDIR/rrsync.called")" "rsync --server -logDtpre.iLsfxCIvu --delete --max-size=20M . blog/live/"
}

@test "only rsync uploads in server mode are accepted" {
  run as anna rsync --sender . blog/live/
  assert_failure 1
  assert_output "Not an rsync upload."
  run as anna rsync --server --delete blog/live/
  assert_failure 1
  assert_output "Not an rsync upload."
  [[ ! -e $BATS_TEST_TMPDIR/rrsync.called ]]
}
