# shellcheck shell=bash
# shellcheck disable=SC2154

load helpers/server

PAGES=${PAGES_CLIENT:-$BATS_TEST_DIRNAME/../target/debug/pages}

setup_e2e() {
  setup_server
  unset PAGES_ADMIN_HOST PAGES_USERS_FILE PAGES_REQUESTS PAGES_TTY
  export PAGES_HOST=pages-test
  export E2E_PERSON=anna E2E_MAX_FILE=20

  mkdir -p "$BATS_TEST_TMPDIR/bin"
  {
    echo "#!$(command -v bash)"
    echo "server=$SERVER"
    declare -p people names protected previews sites internal_previews reserved pages_files domain internal_domain | sed "s/^declare -x /export /"
    cat <<'EOF'
while [[ $1 == -* ]]; do
  [[ $1 != -o ]] || shift
  shift
done
host=$1
shift
if [[ $host == admin-test ]]; then
  exec bash -c "$*"
fi
export SSH_ORIGINAL_COMMAND="$*"
exec bash "$server" "$E2E_PERSON" 100 "$E2E_MAX_FILE" false "${E2E_INTERNAL:-false}"
EOF
  } >"$BATS_TEST_TMPDIR/bin/ssh"
  chmod +x "$BATS_TEST_TMPDIR/bin/ssh"
  PATH=$BATS_TEST_TMPDIR/bin:$PATH

  site=$BATS_TEST_TMPDIR/site
  mkdir -p "$site/css"
  echo '<h1>v1</h1>' >"$site/index.html"
  echo 'body{}' >"$site/css/style.css"
  echo secret >"$site/.env"
}

pages() {
  if [[ $(head -c 2 "$PAGES") == "#!" ]]; then
    bash "$PAGES" "$@"
  else
    "$PAGES" "$@"
  fi
}

answer() {
  export PAGES_TTY=$BATS_TEST_TMPDIR/tty
  echo "$1" >"$PAGES_TTY"
}

tree() {
  (cd "$1" && find . -type f | LC_ALL=C sort)
}

setup() {
  setup_e2e
}
