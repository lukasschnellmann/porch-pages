#!/usr/bin/env bats
# shellcheck disable=SC2154

load helpers/web

@test "every language has the same texts as English" {
  for file in "$LOCALES"/*.json; do
    run diff <(jq -r 'keys[]' "$LOCALES/en.json") <(jq -r 'keys[]' "$file")
    assert_success
  done
}

@test "the site has the default language at the root and every language in its folder" {
  run python3 -I "$WEB" site "$BATS_TEST_DIRNAME/../server/site.html" "$(settings)" "$BATS_TEST_TMPDIR/site"
  assert_success
  for lang in de en; do
    [[ -f $BATS_TEST_TMPDIR/site/$lang/index.html ]]
    run grep -c "name=\"lang\" value=\"$lang\"" "$BATS_TEST_TMPDIR/site/$lang/index.html"
    assert_output 1
  done
  cmp "$BATS_TEST_TMPDIR/site/index.html" "$BATS_TEST_TMPDIR/site/de/index.html"
  run grep -E '\{\{?[A-Za-z.]+\}' "$BATS_TEST_TMPDIR/site/en/index.html"
  assert_failure
  run grep -o '<a href="/de/" lang="de">Deutsch</a>' "$BATS_TEST_TMPDIR/site/en/index.html"
  assert_success
}

@test "a request is stored with its language and a key that approve accepts" {
  start_form
  run post --data-urlencode name=mia --data-urlencode "key=$KEY" --data-urlencode email=mia@example.com -d lang=en
  assert_line "<h1>Request sent</h1>"
  assert_line 200
  run jq -r .lang "$requests/mia.json"
  assert_output en
  jq -r .key "$requests/mia.json" | grep -Exq "$KEY_REGEX"
}

@test "errors answer in the language of the form, unknown languages in the default" {
  start_form
  run post -d name=Bad --data-urlencode "key=$KEY" -d email=mia@example.com -d lang=en
  assert_line "<h1>Invalid name</h1>"
  assert_line 400
  run post -d name=mia -d key=nonsense -d email=mia@example.com -d lang=xx
  assert_line "<h1>Ungültiger Schlüssel</h1>"
  assert_line '<p><a href="/de/">Zurück</a></p>'
}

@test "a taken name, a second request and too many open requests are refused" {
  start_form 1
  echo anna >"$taken"
  run post -d name=anna --data-urlencode "key=$KEY" -d email=a@example.com -d lang=en
  assert_line 409
  run post -d name=mia --data-urlencode "key=$KEY" -d email=m@example.com -d lang=en
  assert_line 200
  run post -d name=mia --data-urlencode "key=$KEY" -d email=m@example.com -d lang=en
  assert_line 503
}

@test "the welcome mail is in the language of the request" {
  run render_mail en
  assert_line --index 0 "Your access to pages.example.com is ready"
  assert_line --index 1 'porch-pages <no-reply@example.com>'
  assert_line "     User pages-mia"
  run render_mail de
  assert_line --index 0 "Dein Zugang für pages.example.com ist bereit"
  run render_mail en "Example Sites"
  assert_line --index 1 "Example Sites <no-reply@example.com>"
}

@test "every pages command in the mail and on the site exists" {
  python3 -I "$WEB" site "$BATS_TEST_DIRNAME/../server/site.html" "$(settings)" "$BATS_TEST_TMPDIR/site"
  usage=$("$PAGES" 2>&1 || true)
  for lang in de en; do
    while read -r command; do
      grep -q "pages $command" <<<"$usage" || fail "pages $command ($lang) is not a command"
    done < <({
      render_mail "$lang"
      cat "$BATS_TEST_TMPDIR/site/$lang/index.html"
    } | grep -oE '(^ +|<code>)pages [a-z-]+' | sed 's/.*pages //' | sort -u)
  done
}
