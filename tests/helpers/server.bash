# shellcheck shell=bash

bats_load_library bats-support
bats_load_library bats-assert

SERVER=$BATS_TEST_DIRNAME/../server/pages-server.sh

setup_server() {
  root=$BATS_TEST_TMPDIR/srv
  export people=$root/pages/people
  export names=$root/pages/names
  export protected=$root/pages/protected
  export previews=$root/static
  export domain=pages.test
  export static_domain=static.test
  export rrsync=$BATS_TEST_TMPDIR/rrsync
  mkdir -p "$people/anna" "$people/bob" "$names" "$protected" "$previews"
  {
    echo "#!$(command -v bash)"
    echo "out=$BATS_TEST_TMPDIR/rrsync.called"
    cat <<'EOF'
printf '%s\n' "$*" "$SSH_ORIGINAL_COMMAND" >"$out"
EOF
  } >"$rrsync"
  chmod +x "$rrsync"
  anubis=false
}

as() {
  local person=$1
  shift
  SSH_ORIGINAL_COMMAND="$*" bash "$SERVER" "$person" 100 20 "$anubis"
}

site_with_staging() {
  as "$1" prepare "$2" staging >/dev/null
  echo "<h1>$2</h1>" >"$people/$1/$2/staging/index.html"
}

assert_link() {
  [[ -L $1 ]] || fail "$1 is not a symlink"
  assert_equal "$(readlink "$1")" "$2"
}

setup() {
  setup_server
}
