# shellcheck shell=bash
# Forced command of every pages key: the only thing a person can run on the homelab.
# people, names, protected, previews, sites, internal_previews, reserved, pages_files, domain and
# internal_domain are set by mkPagesServer.
# Arguments: person, quota (MiB), largest file (MiB), Anubis for the sites (true|false),
# internal sites allowed (true|false).

: "${people:?}" "${names:?}" "${protected:?}" "${previews:?}" "${sites:?}" "${internal_previews:?}" "${reserved:?}" "${pages_files:?}" "${domain:?}" "${internal_domain:?}"

me=$1
quota=$2
max_file=$3
anubis=$4
internal=${5:-false}
home=$people/$me

die() {
  echo "$*" >&2
  exit 1
}

check_name() {
  [[ $1 =~ ^[a-z0-9]+(-[a-z0-9]+)*$ && ${#1} -le 63 ]] ||
    die "Invalid name '$1': lowercase letters, digits and single dashes only."
  [[ $1 != preview ]] || die "'preview' is reserved."
}

# A public site belongs to whoever claimed its name in $names first.
owns() {
  [[ $(readlink "$names/$1" 2>/dev/null) == "../people/$me/$1" ]]
}

# Sets base, links and site_domain for the scope and checks the name; claim=1 allows new sites.
use_scope() {
  local scope=$1 name=$2 claim=${3:-0}
  check_name "$name"
  case $scope in
    public)
      base=$home links=$previews site_domain=$domain
      if ! owns "$name"; then
        ((claim)) || die "You have no site named '$name'."
        ln -sT "../people/$me/$name" "$names/$name" 2>/dev/null ||
          die "'$name' is taken by someone else."
      fi
      ;;
    internal)
      [[ $internal == true ]] || die "This account cannot publish internal sites."
      base=$sites links=$internal_previews site_domain=$internal_domain
      umask 002
      if ! grep -qxF "$name" "$reserved" 2>/dev/null; then
        [[ -d $base/$name ]] || ((claim)) || die "No internal site named '$name'."
      else
        die "'$name' is taken by a homelab service."
      fi
      ;;
    *) die "Scope must be public or internal." ;;
  esac
}

check_target() {
  [[ $1 == preview || $1 == live ]] || die "Target must be preview or live."
}

folder() {
  if [[ $1 == preview ]]; then echo staging; else echo live; fi
}

preview_id() {
  local link
  for link in "$links"/*; do
    if [[ -L $link && $(readlink "$link") == "$base/$1/staging" ]]; then
      echo "${link##*/}"
      return
    fi
  done
}

remove_previews() {
  local link
  for link in "$links"/*; do
    if [[ -L $link && $(readlink "$link") == "$base/$1/staging" ]]; then
      rm -f "$link"
    fi
  done
}

cmd_prepare() {
  [[ $# -eq 3 ]] || die "Usage: prepare <scope> <name> <preview|live>"
  check_target "$3"
  use_scope "$1" "$2" 1
  if [[ $1 == public && $anubis == true ]]; then
    touch "$protected/$2"
  fi
  if [[ $3 == live && -d $base/$2/staging ]]; then
    die "'$2' has a preview; it only goes live through 'pages release'."
  fi
  mkdir -p "$base/$2/$(folder "$3")"
  echo "$max_file"
}

swap() {
  local new=$1 dest=$2
  if [[ ! -d $dest ]]; then
    mv -T "$new" "$dest"
  elif mv --exchange -T "$new" "$dest" 2>/dev/null; then
    rm -rf "$new"
  else
    rm -rf "$new.old"
    mv -T "$dest" "$new.old"
    mv -T "$new" "$dest"
    rm -rf "$new.old"
  fi
}

cmd_upload() {
  [[ $# -eq 3 ]] || die "Usage: upload <scope> <name> <preview|live>"
  check_target "$3"
  use_scope "$1" "$2"
  local name=$2 target
  target=$(folder "$3")
  if [[ $target == live && -d $base/$name/staging ]]; then
    die "'$name' has a preview; it only goes live through 'pages release'."
  fi
  local new=$base/$name/.$target.new mode=private
  [[ $1 == public ]] || mode=shared
  rm -rf "$new"
  if ! "$pages_files" extract "$new" "$max_file" "$mode"; then
    cat >/dev/null
    rm -rf "$new"
    exit 1
  fi
  if [[ ! -f $new/index.html ]]; then
    rm -rf "$new"
    die "The upload has no index.html."
  fi
  "$pages_files" changes "$base/$name/$target" "$new"
  swap "$new" "$base/$name/$target"
}

cmd_preview() {
  [[ $# -eq 3 ]] || die "Usage: preview <scope> <name> <rotate 0|1>"
  use_scope "$1" "$2"
  local name=$2 rotate=$3 current id
  [[ -d $base/$name/staging ]] || die "'$name' has no preview."
  current=$(preview_id "$name")
  if [[ -n $current && $rotate == 0 ]]; then
    id=$current
  else
    id=$(head -c 16 /dev/urandom | base32 | tr -d = | tr '[:upper:]' '[:lower:]')
    ln -sfn "$base/$name/staging" "$links/.$id.new"
    mv -T "$links/.$id.new" "$links/$id"
    if [[ -n $current ]]; then
      rm -f "$links/$current"
    fi
  fi
  echo "https://$id.preview.$site_domain/"
}

cmd_diff() {
  [[ $# -eq 2 ]] || die "Usage: diff <scope> <name>"
  use_scope "$1" "$2"
  [[ -d $base/$2/staging ]] || die "'$2' has no preview."
  "$pages_files" changes "$base/$2/live" "$base/$2/staging"
}

cmd_release() {
  [[ $# -eq 2 ]] || die "Usage: release <scope> <name>"
  use_scope "$1" "$2"
  [[ -d $base/$2/staging ]] || die "'$2' has no preview."
  local new=$base/$2/.live.new
  rm -rf "$new"
  cp -R "$base/$2/staging" "$new"
  swap "$new" "$base/$2/live"
  echo "https://$2.$site_domain/"
}

cmd_url() {
  [[ $# -eq 2 ]] || die "Usage: url <scope> <name>"
  use_scope "$1" "$2"
  echo "https://$2.$site_domain/"
}

# Tab-separated: scope, name, live changed, size, live URL, preview URL.
list_row() {
  local scope=$1 name=$2 size=- changed=- live=- preview=- newest id
  if [[ -d $base/$name/live ]]; then
    size=$(du -sh "$base/$name/live" | cut -f1)
    newest=$(find "$base/$name/live" -type f -printf '%T@\n' | sort -n | tail -n 1)
    if [[ -n $newest ]]; then
      changed=$(date -d "@${newest%.*}" '+%d.%m.%Y %H:%M')
      live="https://$name.$site_domain/"
    fi
  fi
  id=$(preview_id "$name")
  [[ -z $id ]] || preview="https://$id.preview.$site_domain/"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$scope" "$name" "$changed" "$size" "$live" "$preview"
}

cmd_list() {
  [[ $# -eq 0 ]] || die "Usage: list"
  local link name dir
  base=$home links=$previews site_domain=$domain
  for link in "$names"/*; do
    [[ -L $link ]] || continue
    name=${link##*/}
    owns "$name" || continue
    list_row public "$name"
  done
  if [[ $internal == true ]]; then
    base=$sites links=$internal_previews site_domain=$internal_domain
    for dir in "$sites"/*/; do
      name=${dir%/}
      list_row internal "${name##*/}"
    done
  fi
  printf 'quota\t%s\t%s MiB\n' "$(du -sh "$home" | cut -f1)" "$quota"
}

cmd_remove() {
  [[ $# -eq 2 ]] || die "Usage: remove <scope> <name>"
  use_scope "$1" "$2"
  remove_previews "$2"
  rm -rf "${base:?}/$2" || die "Could not remove all files of '$2'."
  if [[ $1 == public ]]; then
    rm -f "$names/$2"
    rm -f "$protected/$2" 2>/dev/null || true
  fi
}

set -euo pipefail
shopt -s nullglob
umask 022

command=${SSH_ORIGINAL_COMMAND:-}
read -r -a words <<<"$command"
[[ ${#words[@]} -ge 1 ]] || die "This key only runs the pages commands; use the pages client."
case ${words[0]} in
  prepare) cmd_prepare "${words[@]:1}" ;;
  upload) cmd_upload "${words[@]:1}" ;;
  preview) cmd_preview "${words[@]:1}" ;;
  diff) cmd_diff "${words[@]:1}" ;;
  release) cmd_release "${words[@]:1}" ;;
  url) cmd_url "${words[@]:1}" ;;
  list) cmd_list "${words[@]:1}" ;;
  remove) cmd_remove "${words[@]:1}" ;;
  *) die "Unknown command '${words[0]}'." ;;
esac
