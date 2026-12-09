# shellcheck shell=bash disable=SC2154
# Runs as root on every switch: dataset, folders and quotas per person, takeovers,
# and deletion of everything that belonged to people no longer configured.
# dir, people, dataset, names, protected, previews, quota (person -> MiB), protect (person -> true|false),
# adopt and adopt_to are set by mkPagesSetup.

set -euo pipefail
shopt -s nullglob

if ! zfs list -H -o name "$dataset" >/dev/null 2>&1; then
  zfs create -o mountpoint="$dir" -o compression=lz4 -o atime=off "$dataset"
fi
[[ $(zfs get -H -o value mounted "$dataset") == yes ]] || zfs mount "$dataset"

chown root:root "$dir"
chmod 0755 "$dir"
install -d -o root -g root -m 0755 "$people"
# Everyone claims names here; the sticky bit keeps people from removing others' links.
install -d -o root -g pages -m 1775 "$names"
# Markers for Anubis, one per site; sticky like names, so people only remove their own.
install -d -o root -g pages -m 1775 "$protected"

for person in "${!quota[@]}"; do
  # Only Caddy may enter besides the owner; files are world-readable but unreachable.
  install -d -o "pages-$person" -g caddy -m 0750 "$people/$person"
  zfs set "userquota@pages-$person=${quota[$person]}M" "$dataset"
done

# Moves a site with its name and preview to another person.
take_over() {
  local name=$1 from=$2 to=$3 link
  if [[ -e $people/$to/$name ]]; then
    echo "Cannot take over $name: $people/$to/$name exists" >&2
    return
  fi
  if [[ -d $people/$from/$name ]]; then
    mv -T "$people/$from/$name" "$people/$to/$name"
    chown -R "pages-$to:pages" "$people/$to/$name"
  fi
  ln -sfn "../people/$to/$name" "$names/.$name.new"
  mv -T "$names/.$name.new" "$names/$name"
  chown -h "pages-$to:pages" "$names/$name"
  for link in "$previews"/*; do
    if [[ -L $link && $(readlink "$link") == "$people/$from/$name/staging" ]]; then
      ln -sfn "$people/$to/$name/staging" "$link.new"
      mv -T "$link.new" "$link"
      chown -h "pages-$to:pages" "$link"
    fi
  done
  echo "Took over $name from $from for $to"
}

for name in "${adopt[@]}"; do
  [[ -L $names/$name ]] || continue
  owner=$(readlink "$names/$name")
  owner=${owner#../people/}
  owner=${owner%%/*}
  [[ $owner == "$adopt_to" ]] || take_over "$name" "$owner" "$adopt_to"
done

# People removed from the configuration lose their sites, names and previews.
for folder in "$people"/*/; do
  person=${folder%/}
  person=${person##*/}
  [[ -v quota[$person] ]] && continue
  for link in "$names"/*; do
    if [[ -L $link && $(readlink "$link") == "../people/$person/"* ]]; then
      rm -f "$link"
    fi
  done
  for link in "$previews"/*; do
    if [[ -L $link && $(readlink "$link") == "$people/$person/"* ]]; then
      rm -f "$link"
    fi
  done
  rm -rf "${people:?}/$person"
  echo "Deleted the sites of $person"
done

# Anubis markers follow the current owner's choice; markers of names nobody holds go away.
for link in "$names"/*; do
  [[ -L $link ]] || continue
  name=${link##*/}
  owner=$(readlink "$link")
  owner=${owner#../people/}
  owner=${owner%%/*}
  if [[ ${protect[$owner]-false} == true ]]; then
    [[ -e $protected/$name ]] || : >"$protected/$name"
    chown "pages-$owner:pages" "$protected/$name"
    chmod 0644 "$protected/$name"
  else
    rm -f "$protected/$name"
  fi
done
for marker in "$protected"/*; do
  [[ -L $names/${marker##*/} ]] || rm -f "$marker"
done
