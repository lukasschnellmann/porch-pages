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
  run as anna prepare public blog live
  assert_success
  assert_output "20"
  assert_link "$names/blog" "../users/anna/blog"
  [[ -d $people/anna/blog/live ]]
  [[ ! -e $protected/blog ]]
}

@test "prepare again on an own name works" {
  as anna prepare public blog live
  run as anna prepare public blog live
  assert_success
}

@test "prepare refuses a name someone else claimed" {
  as bob prepare public blog live
  run as anna prepare public blog live
  assert_failure 1
  assert_output "'blog' is taken by someone else."
  [[ ! -e $people/anna/blog ]]
}

@test "prepare refuses invalid names and targets" {
  run as anna prepare public ../bob live
  assert_failure 1
  assert_output --partial "Invalid name '../bob'"
  run as anna prepare public blog public
  assert_failure 1
  assert_output "Target must be preview or live."
  run as anna prepare blog
  assert_failure 1
  assert_output --partial "Usage: prepare"
}

@test "prepare marks the site for Anubis when the person chose it" {
  anubis=true
  as anna prepare public blog live
  [[ -f $protected/blog ]]
}

@test "a site with a preview only goes live through release" {
  site_with_staging anna blog
  run as anna prepare public blog live
  assert_failure 1
  assert_output "'blog' has a preview; it only goes live through 'pages release'."
}

@test "preview creates a random id and keeps it" {
  site_with_staging anna blog
  run as anna preview public blog 0
  assert_success
  assert_output --regexp '^https://[a-z2-7]{26}\.preview\.pages\.test/$'
  local first=$output id
  id=${first#https://}
  id=${id%%.*}
  assert_link "$previews/$id" "$people/anna/blog/staging"
  run as anna preview public blog 0
  assert_output "$first"
}

@test "rotate replaces the preview id and drops the old one" {
  site_with_staging anna blog
  local first id
  first=$(as anna preview public blog 0)
  run as anna preview public blog 1
  assert_success
  refute_output "$first"
  id=${first#https://}
  id=${id%%.*}
  [[ ! -e $previews/$id && ! -L $previews/$id ]]
  assert_equal "$(find "$previews" -mindepth 1 | wc -l | tr -d ' ')" 1
}

@test "preview needs an own site with a staging folder" {
  site_with_staging bob blog
  run as anna preview public blog 0
  assert_failure 1
  assert_output "You have no site named 'blog'."
  as anna prepare public notes live
  run as anna preview public notes 0
  assert_failure 1
  assert_output "'notes' has no preview."
}

@test "diff lists what release would change and release applies it" {
  site_with_staging anna blog
  run as anna diff public blog
  assert_success
  assert_output --partial "index.html"
  run as anna release public blog
  assert_success
  assert_output "https://blog.pages.test/"
  assert_equal "$(cat "$people/anna/blog/live/index.html")" "<h1>blog</h1>"
  run as anna diff public blog
  assert_output ""
}

@test "release removes files that are gone from the preview" {
  site_with_staging anna blog
  echo old >"$people/anna/blog/staging/old.html"
  as anna release public blog
  rm "$people/anna/blog/staging/old.html"
  as anna release public blog
  [[ ! -e $people/anna/blog/live/old.html ]]
}

@test "release and diff refuse sites without a preview or of others" {
  as anna prepare public blog live
  run as anna release public blog
  assert_failure 1
  assert_output "'blog' has no preview."
  run as bob diff public blog
  assert_failure 1
  assert_output "You have no site named 'blog'."
}

@test "list shows own sites and the quota" {
  site_with_staging anna blog
  as anna release public blog
  as anna preview public blog 0
  as anna prepare public notes preview
  as bob prepare public other live
  run as anna list
  assert_success
  assert_line --index 0 --regexp $'^public\tblog\t[0-9]{2}\\.[0-9]{2}\\.[0-9]{4} [0-9]{2}:[0-9]{2}\t[^\t]+\thttps://blog\\.pages\\.test/\thttps://[a-z2-7]{26}\\.preview\\.pages\\.test/$'
  assert_line --index 1 $'public\tnotes\t-\t-\t-\t-'
  assert_line --index 2 --regexp $'^quota\t[^\t]+\t100 MiB$'
  refute_output --partial other
}

@test "remove deletes the site, its name, preview and marker" {
  anubis=true
  site_with_staging anna blog
  as anna preview public blog 0
  run as anna remove public blog
  assert_success
  [[ ! -e $people/anna/blog && ! -L $names/blog && ! -e $protected/blog ]]
  assert_equal "$(find "$previews" -mindepth 1 | wc -l | tr -d ' ')" 0
}

@test "remove refuses sites of others" {
  as bob prepare public blog live
  run as anna remove public blog
  assert_failure 1
  assert_output "You have no site named 'blog'."
  [[ -d $people/bob/blog ]]
}

@test "upload unpacks a tar archive and lists what changed" {
  as anna prepare public blog live
  mkdir -p "$BATS_TEST_TMPDIR/v1/css"
  echo '<h1>v1</h1>' >"$BATS_TEST_TMPDIR/v1/index.html"
  echo 'body{}' >"$BATS_TEST_TMPDIR/v1/css/style.css"
  run upload anna public blog live "$BATS_TEST_TMPDIR/v1"
  assert_success
  assert_output $'+ css/style.css\n+ index.html'
  assert_equal "$(cat "$people/anna/blog/live/index.html")" "<h1>v1</h1>"
  assert_equal "$(stat -c %a "$people/anna/blog/live/css")" 755
  assert_equal "$(stat -c %a "$people/anna/blog/live/index.html")" 644
  assert_equal "$(find "$people/anna/blog" -maxdepth 1 -name '.*' | wc -l | tr -d ' ')" 0
}

@test "upload replaces the folder, even for changes of the same size" {
  as anna prepare public blog live
  mkdir -p "$BATS_TEST_TMPDIR/v1" "$BATS_TEST_TMPDIR/v2"
  echo '<h1>v1</h1>' >"$BATS_TEST_TMPDIR/v1/index.html"
  echo old >"$BATS_TEST_TMPDIR/v1/old.html"
  echo '<h1>v2</h1>' >"$BATS_TEST_TMPDIR/v2/index.html"
  upload anna public blog live "$BATS_TEST_TMPDIR/v1"
  run upload anna public blog live "$BATS_TEST_TMPDIR/v2"
  assert_success
  assert_output $'* index.html\n- old.html'
  assert_equal "$(cat "$people/anna/blog/live/index.html")" "<h1>v2</h1>"
  [[ ! -e $people/anna/blog/live/old.html ]]
}

@test "upload skips hidden files" {
  as anna prepare public blog live
  crafted_tar hidden | as anna upload public blog live
  assert_equal "$(cd "$people/anna/blog/live" && find . | LC_ALL=C sort)" $'.\n./index.html'
}

@test "upload refuses links, devices and paths outside the folder" {
  as anna prepare public blog live
  echo '<h1>ok</h1>' >"$people/anna/blog/live/index.html"
  local kind
  for kind in symlink hardlink parent device; do
    run as anna upload public blog live < <(crafted_tar "$kind")
    assert_failure 1
    assert_equal "$(cat "$people/anna/blog/live/index.html")" "<h1>ok</h1>"
    [[ ! -e $people/anna/blog/.live.new ]]
  done
  [[ ! -e $BATS_TEST_TMPDIR/evil.html ]]
}

@test "upload keeps absolute paths inside the folder" {
  as anna prepare public blog live
  crafted_tar absolute | as anna upload public blog live
  [[ -f $people/anna/blog/live/tmp/evil.html ]]
}

@test "upload refuses large files, non-archives and sites without index.html" {
  as anna prepare public blog live
  mkdir -p "$BATS_TEST_TMPDIR/big" "$BATS_TEST_TMPDIR/noindex"
  echo x >"$BATS_TEST_TMPDIR/big/index.html"
  head -c $((21 * 1024 * 1024)) /dev/zero >"$BATS_TEST_TMPDIR/big/big.bin"
  echo x >"$BATS_TEST_TMPDIR/noindex/about.html"
  run upload anna public blog live "$BATS_TEST_TMPDIR/big"
  assert_failure 1
  assert_output "Files larger than 20 MiB are not accepted: ./big.bin"
  run as anna upload public blog live <<<"not a tar"
  assert_failure 1
  assert_output "The upload is not a tar archive."
  run upload anna public blog live "$BATS_TEST_TMPDIR/noindex"
  assert_failure 1
  assert_output "The upload has no index.html."
  [[ ! -e $people/anna/blog/.live.new && ! -e $people/anna/blog/live/about.html ]]
}

@test "upload needs an own name and respects the preview" {
  mkdir -p "$BATS_TEST_TMPDIR/v1"
  echo x >"$BATS_TEST_TMPDIR/v1/index.html"
  as bob prepare public blog live
  run upload anna public blog live "$BATS_TEST_TMPDIR/v1"
  assert_failure 1
  assert_output "You have no site named 'blog'."
  site_with_staging anna notes
  run upload anna public notes live "$BATS_TEST_TMPDIR/v1"
  assert_failure 1
  assert_output "'notes' has a preview; it only goes live through 'pages release'."
}

@test "the name preview is reserved in both scopes" {
  run as anna prepare public preview live
  assert_failure 1
  assert_output "'preview' is reserved."
  run as_internal anna prepare internal preview live
  assert_output "'preview' is reserved."
}

@test "unknown scope is refused" {
  run as anna prepare private blog live
  assert_failure 1
  assert_output "Scope must be public or internal."
}

@test "guests cannot use the internal scope" {
  local -a command
  for line in "prepare internal blog live" "url internal blog" "remove internal blog"; do
    read -r -a command <<<"$line"
    run as anna "${command[@]}"
    assert_failure 1
    assert_output "This account cannot publish internal sites."
  done
  [[ ! -e $sites/blog ]]
}

@test "url prints the live URL of an own site" {
  as anna prepare public blog live
  run as anna url public blog
  assert_output "https://blog.pages.test/"
  run as bob url public blog
  assert_failure 1
  assert_output "You have no site named 'blog'."
}

@test "preview links only point to the own staging folder" {
  site_with_staging anna blog
  as anna preview public blog 0
  run as bob preview public blog 0
  assert_failure 1
  for link in "$previews"/*; do
    assert_equal "$(readlink "$link")" "$people/anna/blog/staging"
  done
  as anna remove public blog
  assert_equal "$(find "$previews" -mindepth 1 | wc -l | tr -d ' ')" 0
}

@test "internal deploy, preview, release and remove" {
  mkdir -p "$BATS_TEST_TMPDIR/site"
  echo '<h1>hi</h1>' >"$BATS_TEST_TMPDIR/site/index.html"
  as_internal anna prepare internal notes preview
  internal=true upload anna internal notes preview "$BATS_TEST_TMPDIR/site"
  run as_internal anna preview internal notes 0
  assert_output --regexp '^https://[a-z2-7]{26}\.preview\.home\.test/$'
  local id=${output#https://}
  id=${id%%.*}
  assert_link "$internal_previews/$id" "$sites/anna/notes/staging"
  [[ -z $(ls -A "$previews") ]]
  run as_internal anna release internal notes
  assert_output "https://notes.home.test/"
  [[ -f $sites/anna/notes/live/index.html ]]
  assert_link "$internal_names/notes" "../users/anna/notes"
  [[ ! -e $names/notes ]]
  assert_equal "$(stat -c %a "$sites/anna/notes/staging/index.html")" 644
  assert_equal "$(stat -c %a "$sites/anna/notes/staging")" 755
  as_internal anna remove internal notes
  [[ ! -e $sites/anna/notes && ! -L $internal_names/notes && -z $(ls -A "$internal_previews") ]]
}

@test "internal sites belong to whoever claimed the name" {
  as_internal anna prepare internal notes live
  run as_internal bob prepare internal notes live
  assert_failure 1
  assert_output "'notes' is taken by someone else."
  run as_internal bob remove internal notes
  assert_failure 1
  assert_output "You have no site named 'notes'."
  [[ -d $sites/anna/notes/live && ! -e $sites/bob/notes ]]
  run as_internal bob prepare public notes live
  assert_success
  assert_link "$names/notes" "../users/bob/notes"
}

@test "internal names of homelab services are refused" {
  run as_internal anna prepare internal grafana live
  assert_failure 1
  assert_output "'grafana' is taken by a homelab service."
  run as_internal anna url internal notes
  assert_output "You have no site named 'notes'."
}

@test "list shows internal rows only when permitted" {
  as_internal anna prepare internal notes live
  run as_internal anna list
  assert_line --index 0 --regexp $'^internal\tnotes\t-\t[^\t]+\t-\t-$'
  run as anna list
  refute_output --partial internal
}
