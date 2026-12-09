# shellcheck shell=bash

bats_load_library bats-support
bats_load_library bats-assert

PAGES=${PAGES_CLIENT:-$BATS_TEST_DIRNAME/../target/debug/pages}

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
while [[ $1 == -o ]]; do
  echo "$2" >>"$stubs/options"
  shift 2
done
[[ $1 != -O ]] || exit 0
host=$1
shift
echo "ssh $host $*" >>"$stubs/calls"
key=${1%% *}
[[ $key != upload ]] || cat >"$stubs/upload.tar"
[[ $key != tar && $key != bash ]] || cat >"$stubs/stdin.$key"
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
  case $(uname -s) in
    MINGW* | MSYS* | CYGWIN*)
      PAGES_SSH_COMMAND="$(cygpath -s -w "$shell") $(cygpath -s -w "$stubs/bin/ssh")"
      export PAGES_SSH_COMMAND
      ;;
  esac
}

setup() {
  unset PAGES_ADMIN_HOST PAGES_INTERNAL_DOMAIN PAGES_USERS_FILE PAGES_REQUESTS PAGES_TTY PAGES_SITES PAGES_PREVIEWS PAGES_RESERVED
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
  if [[ $(head -c 2 "$PAGES") == "#!" ]]; then
    bash "$PAGES" "$@"
  else
    "$PAGES" "$@"
  fi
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
