#!/usr/bin/env bats
# shellcheck disable=SC2154

load helpers/common

@test "no command prints usage" {
  run pages
  assert_failure 2
  assert_output --partial "Usage:"
  refute_remote
}

@test "unknown command says so and prints usage" {
  run pages frobnicate
  assert_failure 2
  assert_line --index 0 "Unknown command 'frobnicate'."
  assert_output --partial "Usage:"
}

@test "help prints usage and succeeds" {
  for flag in --help -h help; do
    run pages "$flag"
    assert_success
    assert_line --index 0 "Usage:"
  done
}

@test "without PAGES_HOST it says what to set" {
  unset PAGES_HOST
  run pages list
  assert_failure 1
  assert_output --partial "PAGES_HOST is not set."
  run cat "$stubs/calls"
  assert_output ""
}

@test "a failed connection explains the first connection and the ssh config" {
  echo 255 >"$stubs/exits/list"
  run pages list
  assert_failure 255
  assert_output --partial "Could not connect to pages-test. On the first connection, run \`ssh pages-test\` once"
}

@test "usage hides admin commands without admin host" {
  run pages
  refute_output --partial "pages approve"
  refute_output --partial "internal by default"
}

@test "invalid site names are refused before any remote call" {
  local name
  for name in Blog a--b -a a- a_b "a b" "" "$(printf 'a%.0s' {1..64})"; do
    run pages remove "$name"
    assert_failure
    refute_remote
  done
  run pages remove Blog
  assert_failure 1
  assert_output "Invalid name 'Blog': lowercase letters, digits and single dashes only."
}

@test "a 63 character name is accepted" {
  local name
  name=$(printf 'a%.0s' {1..63})
  run pages deploy "$name" "$site"
  assert_called "ssh pages-test prepare public $name live"
}

@test "deploy needs a name and a source" {
  run pages deploy blog
  assert_failure 2
  run pages deploy blog "$site" extra
  assert_failure 2
}

@test "deploy refuses unknown options" {
  run pages deploy --force blog "$site"
  assert_failure 2
  refute_remote
}

@test "deploy refuses a missing source" {
  run pages deploy blog "$BATS_TEST_TMPDIR/nope"
  assert_failure 1
  assert_output --partial "is neither a folder nor a file"
}

@test "deploy refuses a single file that is not html" {
  echo x >"$BATS_TEST_TMPDIR/notes.txt"
  run pages deploy blog "$BATS_TEST_TMPDIR/notes.txt"
  assert_failure 1
  assert_output "A single file must be an .html file."
}

@test "deploy refuses a folder without index.html" {
  rm "$site/index.html"
  run pages deploy blog "$site"
  assert_failure 1
  assert_output --partial "has no index.html"
  refute_remote
}

@test "deploy refuses symlinks and lists them" {
  ln -s index.html "$site/link.html"
  run pages deploy blog "$site"
  assert_failure 1
  assert_output --partial "Symlinks are not allowed:"
  assert_output --partial "/link.html"
  refute_remote
}

@test "deploy uploads a folder to live" {
  mkdir "$site/css"
  echo 'body{}' >"$site/css/style.css"
  echo secret >"$site/.env"
  mkdir "$site/.git"
  echo x >"$site/.git/config"
  reply prepare 20
  reply upload $'+ css/style.css\n+ index.html'
  reply url "https://blog.pages.test/"
  run pages deploy blog "$site/"
  assert_success
  assert_output $'  + css/style.css\n  + index.html\nLive: https://blog.pages.test/'
  assert_called "ssh pages-test prepare public blog live"
  assert_called "ssh pages-test upload public blog live"
  assert_equal "$(tar -tf "$stubs/upload.tar")" $'./css/style.css\n./index.html'
}

@test "deploy of a single html file uploads it as index.html" {
  echo '<p>x</p>' >"$BATS_TEST_TMPDIR/page.html"
  reply prepare 20
  run pages deploy blog "$BATS_TEST_TMPDIR/page.html"
  assert_success
  assert_equal "$(tar -tf "$stubs/upload.tar")" "./index.html"
}

@test "deploy refuses files above the server's limit" {
  reply prepare 0
  run pages deploy blog "$site"
  assert_failure 1
  assert_output --partial "Files larger than 0 MiB are not accepted:"
  refute_output --partial "Live:"
}

@test "deploy stops on an unexpected server answer" {
  reply prepare "nonsense"
  run pages deploy blog "$site"
  assert_failure 1
  assert_output --partial "Unexpected answer from the server. Get the current pages"
}

@test "ls is list and says when there are no sites" {
  reply list $'quota\t0\t100 MiB'
  run pages ls
  assert_success
  assert_line --index 0 "No sites yet."
}

@test "admin commands are unavailable without admin host" {
  local cmd
  for cmd in requests "approve anna" "reject anna"; do
    # shellcheck disable=SC2086
    run pages $cmd
    assert_failure 2
  done
  refute_remote
}

@test "release says when live matches the preview" {
  run pages release blog
  assert_success
  assert_output "Live already matches the preview."
  refute_line --partial "Live:"
}

@test "release publishes after confirmation" {
  reply diff ">f+++++++++ new.html"
  reply release "https://blog.pages.test/"
  reply url "https://blog.pages.test/"
  answer y
  run pages release blog
  assert_success
  assert_called "ssh pages-test release public blog"
  assert_line "Live: https://blog.pages.test/"
}

@test "--version prints the version without a remote call" {
  run pages --version
  assert_success
  assert_output --regexp '^pages [0-9]+\.[0-9]+\.[0-9]+(-dev)?$'
  refute_remote
}

@test "an empty server answer points to the current client" {
  run pages deploy blog "$site"
  assert_failure 1
  assert_output "Unexpected answer from the server. Get the current pages from https://github.com/lukasschnellmann/porch-pages/releases/latest (this is $(pages --version | cut -d' ' -f2))."
}

@test "a failing prepare shows only the server's message" {
  exit_with prepare 1
  run pages deploy blog "$site"
  assert_failure 1
  refute_output --partial "Unexpected answer"
}

@test "-- ends the deploy options" {
  reply prepare 20
  run pages preview -- blog "$site"
  assert_success
  assert_called "ssh pages-test prepare public blog preview"
}

@test "all connections of a call share one ssh master that is cleaned up" {
  case $(uname -s) in
    MINGW* | MSYS* | CYGWIN*) skip "no ssh multiplexing on Windows" ;;
  esac
  reply prepare 20
  run pages preview blog "$site"
  assert_success
  grep -qx "ControlMaster=auto" "$stubs/options"
  local path
  path=$(sed -n 's|^ControlPath=||p' "$stubs/options" | sort -u)
  assert_equal "$(wc -l <<<"$path" | tr -d ' ')" 1
  [[ $path == /tmp/pages.*/%C ]]
  [[ ! -e ${path%/%C} ]]
}

@test "preview prints the preview and how to release" {
  reply prepare 20
  reply preview "https://abc.preview.pages.test/"
  run pages preview blog "$site"
  assert_success
  assert_called "ssh pages-test preview public blog 0"
  assert_line "Preview: https://abc.preview.pages.test/"
  assert_line "Go live with: pages release blog"
}

@test "--internal selects the internal scope anywhere after the command" {
  reply prepare 20
  reply preview "https://abc.preview.home.test/"
  run pages preview blog "$site" --internal
  assert_success
  assert_called "ssh pages-test prepare internal blog preview"
  assert_called "ssh pages-test upload internal blog preview"
  assert_line "Go live with: pages release --internal blog"
  run pages deploy --internal blog "$site"
  assert_called "ssh pages-test prepare internal blog live"
}

@test "-- ends the flags and old flags are gone" {
  run pages deploy blog -- --internal
  assert_failure
  refute_line --partial "prepare internal"
  for flag in --staging --named --public; do
    run pages deploy "$flag" blog "$site"
    assert_failure 2
  done
  run pages list --internal
  assert_failure 2
}

@test "list shows one table and the quota" {
  reply list $'public\tblog\t01.12.2026 10:00\t12K\thttps://blog.pages.test/\t-\ninternal\tnotes\t-\t-\t-\thttps://x.preview.home.test/\nquota\t1.2M\t100 MiB'
  run pages ls
  assert_success
  assert_line --index 0 --regexp '^NAME +KIND +CHANGED +SIZE +LIVE +PREVIEW$'
  assert_line --index 1 --regexp '^blog +public +01\.12\.2026 10:00 +12K +https://blog\.pages\.test/ +-$'
  assert_line --index 2 --regexp '^notes +internal +- +- +- +https://x\.preview\.home\.test/$'
  assert_line --index 3 "Used 1.2M of 100 MiB."
}

@test "rotate asks for a new preview id" {
  reply preview "https://new.preview.pages.test/"
  run pages rotate blog
  assert_success
  assert_called "ssh pages-test preview public blog 1"
  assert_output $'Preview: https://new.preview.pages.test/\nThe previous preview URL no longer works.'
}

@test "release lists the changes and stops without confirmation" {
  reply url "https://blog.pages.test/"
  reply diff "+ new.html"
  answer n
  run pages release blog
  assert_failure 1
  assert_line "These changes will go live at https://blog.pages.test/:"
  assert_line "  + new.html"
  run grep -q "release" "$stubs/calls"
  assert_failure
}

@test "remove asks with the URL from the server" {
  reply url "https://blog.pages.test/"
  answer n
  run pages remove blog
  assert_failure 1
  assert_called "ssh pages-test url public blog"
  run grep -q " remove " "$stubs/calls"
  assert_failure
  answer y
  run pages remove blog
  assert_success
  assert_called "ssh pages-test remove public blog"
  assert_line "Removed blog."
}

@test "rm is remove" {
  reply url "https://notes.home.test/"
  answer y
  run pages rm --internal notes
  assert_success
  assert_called "ssh pages-test remove internal notes"
}
