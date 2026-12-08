# shellcheck shell=bash

bats_load_library bats-support
bats_load_library bats-assert

PAGES=$BATS_TEST_DIRNAME/../bin/pages

# Fake ssh and rsync: every call is appended to $stubs/calls. ssh answers with
# $stubs/replies/<first word of the remote command> and exits with $stubs/exits/<word>.
setup_stubs() {
  stubs=$BATS_TEST_TMPDIR/stubs
  mkdir -p "$stubs/bin" "$stubs/replies" "$stubs/exits"
  : >"$stubs/calls"
  local shell
  shell=$(command -v bash)

  {
    echo "#!$shell"
    echo "stubs=$stubs"
    cat <<'EOF'
while [[ $1 == -o ]]; do shift 2; done
host=$1
shift
echo "ssh $host $*" >>"$stubs/calls"
key=${1%% *}
[[ ! -f $stubs/replies/$key ]] || cat "$stubs/replies/$key"
exit "$(cat "$stubs/exits/$key" 2>/dev/null || echo 0)"
EOF
  } >"$stubs/bin/ssh"

  {
    echo "#!$shell"
    echo "stubs=$stubs"
    cat <<'EOF'
echo "rsync $*" >>"$stubs/calls"
src=${*: -2:1}
(cd "$src" && find . -type f | sort) >"$stubs/uploaded"
EOF
  } >"$stubs/bin/rsync"

  chmod +x "$stubs/bin/ssh" "$stubs/bin/rsync"
  PATH=$stubs/bin:$PATH
}

setup() {
  unset PAGES_ADMIN_HOST PAGES_INTERNAL_DOMAIN PAGES_USERS_FILE PAGES_REQUESTS PAGES_TTY
  export PAGES_HOST=pages-test
  export PAGES_DOMAIN=pages.test
  export PAGES_STATIC_DOMAIN=static.test
  setup_stubs
  site=$BATS_TEST_TMPDIR/site
  mkdir -p "$site"
  echo '<h1>hi</h1>' >"$site/index.html"
}

as_admin() {
  export PAGES_ADMIN_HOST=admin-test
  export PAGES_INTERNAL_DOMAIN=home.test
}

pages() {
  "${PAGES_TEST_BASH:-bash}" "$PAGES" "$@"
}

reply() {
  printf '%s\n' "$2" >"$stubs/replies/$1"
}

exit_with() {
  echo "$2" >"$stubs/exits/$1"
}

assert_called() {
  grep -qxF -- "$1" "$stubs/calls" || fail "not called: $1"$'\n'"calls:"$'\n'"$(cat "$stubs/calls")"
}

refute_remote() {
  [[ ! -s $stubs/calls ]] || fail "unexpected calls:"$'\n'"$(cat "$stubs/calls")"
}

answer() {
  export PAGES_TTY=$BATS_TEST_TMPDIR/tty
  echo "$1" >"$PAGES_TTY"
}
