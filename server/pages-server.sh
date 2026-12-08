# shellcheck shell=bash
# Forced command of every pages key: the only thing a person can run on the homelab.
# people, names, protected, previews, rrsync, domain and static_domain are set by default.nix.
# Arguments: person, quota (MiB), largest file (MiB), Anubis for the sites (true|false).

: "${people:?}" "${names:?}" "${protected:?}" "${previews:?}" "${rrsync:?}" "${pages_files:?}" "${domain:?}" "${static_domain:?}"

me=$1
quota=$2
max_file=$3
anubis=$4
home=$people/$me

die() {
  echo "$*" >&2
  exit 1
}

check_name() {
  [[ $1 =~ ^[a-z0-9]+(-[a-z0-9]+)*$ && ${#1} -le 63 ]] ||
    die "Invalid name '$1': lowercase letters, digits and single dashes only."
}

# A site belongs to whoever claimed its name in $names first.
owns() {
  [[ $(readlink "$names/$1" 2>/dev/null) == "../people/$me/$1" ]]
}

check_owned() {
  check_name "$1"
  owns "$1" || die "You have no site named '$1'."
}

# Prints the first preview id of a site, or nothing.
preview_id() {
  local link
  for link in "$previews"/*; do
    if [[ -L $link && $(readlink "$link") == "../pages/people/$me/$1/staging" ]]; then
      echo "${link##*/}"
      return
    fi
  done
}

remove_previews() {
  local link
  for link in "$previews"/*; do
    if [[ -L $link && $(readlink "$link") == "../pages/people/$me/$1/staging" ]]; then
      rm -f "$link"
    fi
  done
}

# Upload into the own folder only; symlinks arrive as harmless munged links.
# The size limit goes last, since rsync takes the last value of an option.
cmd_rsync() {
  local -a args out=()
  read -r -a args <<<"$SSH_ORIGINAL_COMMAND"
  [[ ${args[0]} == rsync && ${args[1]-} == --server ]] || die "Not an rsync upload."
  logger -t pages-server "$me uploaded with rsync; their pages client is outdated" 2>/dev/null || true
  local arg inserted=0
  for arg in "${args[@]}"; do
    if [[ $arg == . && $inserted == 0 ]]; then
      out+=("--max-size=${max_file}M")
      inserted=1
    fi
    out+=("$arg")
  done
  ((inserted)) || die "Not an rsync upload."
  cd "$home" || die "No folder for $me."
  SSH_ORIGINAL_COMMAND="${out[*]}" exec "$rrsync" -wo -munge "$home"
}

# Claims the name if it is free, creates the upload folder, prints the file size limit and live URL.
cmd_prepare() {
  [[ $# -eq 2 ]] || die "Usage: prepare <name> <staging|live>"
  local name=$1 target=$2
  check_name "$name"
  [[ $target == staging || $target == live ]] || die "Target must be staging or live."
  if ! owns "$name"; then
    ln -sT "../people/$me/$name" "$names/$name" 2>/dev/null ||
      die "'$name' is taken by someone else."
  fi
  # pages-setup sets the same on every switch; this covers sites claimed in between.
  if [[ $anubis == true ]]; then
    touch "$protected/$name"
  fi
  if [[ $target == live && -d $home/$name/staging ]]; then
    die "'$name' has a preview; deploy with --staging, then 'pages release $name'."
  fi
  mkdir -p "$home/$name/$target"
  echo "$max_file https://$name.$domain/"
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
  [[ $# -eq 2 ]] || die "Usage: upload <name> <staging|live>"
  local name=$1 target=$2
  check_owned "$name"
  [[ $target == staging || $target == live ]] || die "Target must be staging or live."
  if [[ $target == live && -d $home/$name/staging ]]; then
    die "'$name' has a preview; deploy with --staging, then 'pages release $name'."
  fi
  local new=$home/$name/.$target.new
  rm -rf "$new"
  if ! "$pages_files" extract "$new" "$max_file"; then
    cat >/dev/null
    rm -rf "$new"
    exit 1
  fi
  if [[ ! -f $new/index.html ]]; then
    rm -rf "$new"
    die "The upload has no index.html."
  fi
  "$pages_files" changes "$home/$name/$target" "$new"
  swap "$new" "$home/$name/$target"
}

# Prints the preview URL, creating or replacing the id as asked.
cmd_preview() {
  [[ $# -eq 3 ]] || die "Usage: preview <name> <named 0|1> <rotate 0|1>"
  local name=$1 named=$2 rotate=$3
  check_owned "$name"
  [[ -d $home/$name/staging ]] || die "'$name' has no preview."
  local current id
  current=$(preview_id "$name")
  if [[ -n $current && $rotate == 0 ]] && [[ $named == 0 || $current == "$name" ]]; then
    id=$current
  else
    if [[ $named == 1 ]]; then
      id=$name
    else
      id=$(head -c 16 /dev/urandom | base32 | tr -d = | tr '[:upper:]' '[:lower:]')
    fi
    if [[ $id != "$current" ]] && [[ -e $previews/$id || -L $previews/$id ]]; then
      die "The preview id '$id' is taken."
    fi
    ln -sfn "../pages/people/$me/$name/staging" "$previews/.$id.new"
    mv -T "$previews/.$id.new" "$previews/$id"
    if [[ -n $current && $current != "$id" ]]; then
      rm -f "$previews/$current"
    fi
  fi
  echo "https://$static_domain/$id/"
}

cmd_diff() {
  [[ $# -eq 1 ]] || die "Usage: diff <name>"
  check_owned "$1"
  [[ -d $home/$1/staging ]] || die "'$1' has no preview to release."
  "$pages_files" changes "$home/$1/live" "$home/$1/staging"
}

cmd_release() {
  [[ $# -eq 1 ]] || die "Usage: release <name>"
  check_owned "$1"
  [[ -d $home/$1/staging ]] || die "'$1' has no preview to release."
  local new=$home/$1/.live.new
  rm -rf "$new"
  cp -R "$home/$1/staging" "$new"
  swap "$new" "$home/$1/live"
  echo "https://$1.$domain/"
}

# Tab-separated: name, live changed, size, live URL, preview URL; last line: used and quota.
cmd_list() {
  [[ $# -eq 0 ]] || die "Usage: list"
  local link name size changed newest live preview id
  for link in "$names"/*; do
    [[ -L $link ]] || continue
    name=${link##*/}
    owns "$name" || continue
    size=- changed=- live=- preview=-
    if [[ -d $home/$name/live ]]; then
      size=$(du -sh "$home/$name/live" | cut -f1)
      newest=$(find "$home/$name/live" -type f -printf '%T@\n' | sort -n | tail -n 1)
      if [[ -n $newest ]]; then
        changed=$(date -d "@${newest%.*}" '+%d.%m.%Y %H:%M')
        live="https://$name.$domain/"
      fi
    fi
    id=$(preview_id "$name")
    [[ -z $id ]] || preview="https://$static_domain/$id/"
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$changed" "$size" "$live" "$preview"
  done
  printf 'quota\t%s\t%s MiB\n' "$(du -sh "$home" | cut -f1)" "$quota"
}

cmd_remove() {
  [[ $# -eq 1 ]] || die "Usage: remove <name>"
  check_owned "$1"
  remove_previews "$1"
  rm -rf "${home:?}/$1"
  rm -f "$names/$1"
  # A leftover marker is harmless: pages-setup drops it on the next switch.
  rm -f "$protected/$1" 2>/dev/null || true
}

set -euo pipefail
shopt -s nullglob
umask 022

command=${SSH_ORIGINAL_COMMAND:-}
read -r -a words <<<"$command"
[[ ${#words[@]} -ge 1 ]] || die "This key only runs the pages commands; use the pages client."
case ${words[0]} in
  rsync) cmd_rsync ;;
  prepare) cmd_prepare "${words[@]:1}" ;;
  upload) cmd_upload "${words[@]:1}" ;;
  preview) cmd_preview "${words[@]:1}" ;;
  diff) cmd_diff "${words[@]:1}" ;;
  release) cmd_release "${words[@]:1}" ;;
  list) cmd_list "${words[@]:1}" ;;
  remove) cmd_remove "${words[@]:1}" ;;
  *) die "Unknown command '${words[0]}'." ;;
esac
