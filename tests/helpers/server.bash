# shellcheck shell=bash

bats_load_library bats-support
bats_load_library bats-assert

SERVER=$BATS_TEST_DIRNAME/../server/pages-server.sh

setup_server() {
  root=$BATS_TEST_TMPDIR/srv
  export dir=$root/pages
  people=$dir/public/users
  names=$dir/public/names
  protected=$dir/public/protected
  previews=$dir/public/previews
  sites=$dir/internal/users
  internal_names=$dir/internal/names
  internal_previews=$dir/internal/previews
  export reserved=$root/reserved
  export domain=pages.test
  export internal_domain=home.test
  mkdir -p "$people/anna" "$people/bob" "$names" "$protected" "$previews" "$sites/anna" "$sites/bob" "$internal_names" "$internal_previews"
  echo grafana >"$reserved"
  export pages_files=$BATS_TEST_TMPDIR/pages-files
  {
    echo "#!$(command -v bash)"
    echo "exec python3 -I $BATS_TEST_DIRNAME/../server/pages-files.py \"\$@\""
  } >"$pages_files"
  chmod +x "$pages_files"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  {
    echo "#!$(command -v bash)"
    echo "echo \"\$*\" >>$BATS_TEST_TMPDIR/logger.log"
  } >"$BATS_TEST_TMPDIR/bin/logger"
  chmod +x "$BATS_TEST_TMPDIR/bin/logger"
  PATH=$BATS_TEST_TMPDIR/bin:$PATH
  anubis=false
  internal=false
}

upload() {
  local person=$1 scope=$2 name=$3 target=$4 src=$5
  (cd "$src" && find . -type f | LC_ALL=C sort | tar -cf - -T -) | as "$person" upload "$scope" "$name" "$target"
}

crafted_tar() {
  python3 -I -c '
import io, sys, tarfile
out = tarfile.open(fileobj=sys.stdout.buffer, mode="w|")
def add(name, data=b"x", kind=tarfile.REGTYPE, link=""):
    info = tarfile.TarInfo(name)
    info.type, info.linkname = kind, link
    info.size = len(data) if kind == tarfile.REGTYPE else 0
    out.addfile(info, io.BytesIO(data) if kind == tarfile.REGTYPE else None)
add("./index.html", b"<h1>evil</h1>")
kind = sys.argv[1]
if kind == "symlink": add("./link", kind=tarfile.SYMTYPE, link="/etc/passwd")
if kind == "hardlink": add("./hard", kind=tarfile.LNKTYPE, link="./index.html")
if kind == "absolute": add("/tmp/evil.html")
if kind == "parent": add("../../evil.html")
if kind == "device": add("./dev", kind=tarfile.CHRTYPE)
if kind == "hidden": add("./.git/config"); add("./._index.html")
out.close()
' "$1"
}

as() {
  local person=$1
  shift
  SSH_ORIGINAL_COMMAND="$*" bash "$SERVER" "$person" 100 20 "$anubis" "$internal"
}

as_internal() {
  internal=true as "$@"
}

site_with_staging() {
  as "$1" prepare public "$2" preview >/dev/null
  echo "<h1>$2</h1>" >"$people/$1/$2/staging/index.html"
}

assert_link() {
  [[ -L $1 ]] || fail "$1 is not a symlink"
  assert_equal "$(readlink "$1")" "$2"
}

setup() {
  setup_server
}
