#!/usr/bin/env bats
# shellcheck disable=SC2154

load helpers/common

@test "no command prints usage" {
  run pages
  assert_failure 2
  assert_output --partial "Usage:"
  refute_remote
}

@test "unknown command prints usage" {
  run pages frobnicate
  assert_failure 2
  assert_output --partial "Usage:"
}

@test "usage hides admin commands without admin host" {
  run pages
  refute_output --partial "pages approve"
  refute_output --partial "internal by default"
}

@test "usage shows admin commands and internal sites for the admin" {
  as_admin
  run pages
  assert_output --partial "pages approve <person>"
  assert_output --partial "https://<name>.home.test"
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
  assert_called "ssh pages-test prepare $name live"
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

@test "--named only works with --staging" {
  run pages deploy --named blog "$site"
  assert_failure 1
  assert_output --partial "--named only applies to previews"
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
  assert_output --partial "$site/link.html"
  refute_remote
}

@test "deploy uploads a folder to live" {
  mkdir "$site/css"
  echo 'body{}' >"$site/css/style.css"
  echo secret >"$site/.env"
  mkdir "$site/.git"
  echo x >"$site/.git/config"
  reply prepare "20 https://blog.pages.test/"
  reply upload $'+ css/style.css\n+ index.html'
  run pages deploy blog "$site/"
  assert_success
  assert_output $'  + css/style.css\n  + index.html\nLive: https://blog.pages.test/'
  assert_called "ssh pages-test prepare blog live"
  assert_called "ssh pages-test upload blog live"
  assert_equal "$(tar -tf "$stubs/upload.tar")" $'./css/style.css\n./index.html'
}

@test "deploy of a single html file uploads it as index.html" {
  echo '<p>x</p>' >"$BATS_TEST_TMPDIR/page.html"
  reply prepare "20 https://blog.pages.test/"
  run pages deploy blog "$BATS_TEST_TMPDIR/page.html"
  assert_success
  assert_equal "$(tar -tf "$stubs/upload.tar")" "./index.html"
}

@test "deploy --staging prints the preview and how to release" {
  reply prepare "20 https://blog.pages.test/"
  reply preview "https://static.test/abc/"
  run pages deploy --staging blog "$site"
  assert_success
  assert_called "ssh pages-test prepare blog staging"
  assert_called "ssh pages-test preview blog 0 0"
  assert_output --partial "Preview: https://static.test/abc/"
  assert_output --partial "Publish with: pages release blog"
}

@test "deploy --staging --named asks for a named preview" {
  reply prepare "20 https://blog.pages.test/"
  run pages deploy --staging --named blog "$site"
  assert_called "ssh pages-test preview blog 1 0"
}

@test "deploy refuses files above the server's limit" {
  reply prepare "0 https://blog.pages.test/"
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

@test "list shows a table and the quota" {
  reply list $'blog\t01.12.2026 10:00\t12K\thttps://blog.pages.test/\t-\nquota\t1.2M\t100 MiB'
  run pages list
  assert_success
  assert_line --index 0 --regexp '^NAME +LIVE CHANGED +SIZE +LIVE +PREVIEW$'
  assert_line --index 1 --regexp '^blog +01.12.2026 10:00 +12K +https://blog.pages.test/ +-$'
  assert_line --index 2 "Used 1.2M of 100 MiB."
}

@test "ls is list and says when there are no sites" {
  reply list $'quota\t0\t100 MiB'
  run pages ls
  assert_success
  assert_line --index 0 "No sites yet."
}

@test "rotate asks for a new preview id" {
  reply preview "https://static.test/new/"
  run pages rotate blog
  assert_success
  assert_called "ssh pages-test preview blog 0 1"
  assert_output --partial "The previous preview URL no longer works."
  run pages rotate --named blog
  assert_called "ssh pages-test preview blog 1 1"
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

@test "--public is accepted and ignored without the admin setup" {
  reply prepare "20 https://blog.pages.test/"
  run pages deploy blog --public "$site"
  assert_success
  assert_called "ssh pages-test prepare blog live"
}

@test "the admin deploys internal sites by default" {
  as_admin
  exit_with grep 1
  exit_with test 1
  run pages deploy blog "$site"
  assert_success
  assert_called "ssh admin-test grep -qxF blog /etc/homelab/reserved-sites"
  assert_called "ssh admin-test tar -xf - -C /srv/sites/blog/.live.new --no-same-owner"
  assert_equal "$(tar -tf "$stubs/stdin.tar")" "./index.html"
  assert_output "Live (internal): https://blog.home.test/"
}

@test "the admin cannot take a reserved name" {
  as_admin
  run pages deploy blog "$site"
  assert_failure 1
  assert_output "'blog' is taken by a homelab service."
}

@test "--public anywhere sends the admin to the public sites" {
  as_admin
  reply prepare "20 https://blog.pages.test/"
  reply preview "https://static.test/abc/"
  run pages deploy --staging blog "$site" --public
  assert_success
  assert_called "ssh pages-test prepare blog staging"
  assert_output --partial "Publish with: pages release --public blog"
}

@test "release says when live matches the preview" {
  run pages release blog
  assert_success
  assert_output "Live already matches the preview."
  refute_line --partial "Live:"
}

@test "release lists the changes and stops without confirmation" {
  reply diff $'>f+++++++++ new.html\n*deleting   old.html'
  answer n
  run pages release blog
  assert_failure 1
  assert_line --index 0 "These changes will go live at https://blog.pages.test/:"
  assert_line --index 1 "  >f+++++++++ new.html"
  assert_line --index 2 "  *deleting   old.html"
  assert_output --partial "Aborted, nothing published."
  refute_output --partial "Live:"
}

@test "release publishes after confirmation" {
  reply diff ">f+++++++++ new.html"
  reply release "https://blog.pages.test/"
  answer y
  run pages release blog
  assert_success
  assert_called "ssh pages-test release blog"
  assert_line "Live: https://blog.pages.test/"
}

@test "remove needs confirmation" {
  answer n
  run pages remove blog
  assert_failure 1
  assert_output --partial "Aborted, nothing removed."
  refute_remote
  answer y
  run pages remove blog
  assert_success
  assert_called "ssh pages-test remove blog"
  assert_output --partial "Removed blog."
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
  assert_output "Unexpected answer from the server. Get the current pages from https://pages.test/pages (this is $(pages --version | cut -d' ' -f2))."
}

@test "a failing prepare shows only the server's message" {
  exit_with prepare 1
  run pages deploy blog "$site"
  assert_failure 1
  refute_output --partial "Unexpected answer"
}

@test "deploy flags may follow the name and source" {
  reply prepare "20 https://blog.pages.test/"
  run pages deploy blog "$site" --named --staging
  assert_success
  assert_called "ssh pages-test prepare blog staging"
  assert_called "ssh pages-test preview blog 1 0"
}

@test "-- ends the deploy options" {
  reply prepare "20 https://blog.pages.test/"
  run pages deploy --staging -- blog "$site"
  assert_success
  assert_called "ssh pages-test prepare blog staging"
}

@test "rotate takes --named before or after the name, and one name only" {
  run pages rotate blog --named
  assert_success
  assert_called "ssh pages-test preview blog 1 1"
  run pages rotate blog notes
  assert_failure 2
  run pages rotate --staging blog
  assert_failure 2
}

@test "all connections of a call share one ssh master that is cleaned up" {
  case $(uname -s) in
    MINGW* | MSYS* | CYGWIN*) skip "no ssh multiplexing on Windows" ;;
  esac
  reply prepare "20 https://blog.pages.test/"
  run pages deploy --staging blog "$site"
  assert_success
  grep -qx "ControlMaster=auto" "$stubs/options"
  local path
  path=$(sed -n 's|^ControlPath=||p' "$stubs/options" | sort -u)
  assert_equal "$(wc -l <<<"$path" | tr -d ' ')" 1
  [[ $path == /tmp/pages.*/%C ]]
  [[ ! -e ${path%/%C} ]]
}
