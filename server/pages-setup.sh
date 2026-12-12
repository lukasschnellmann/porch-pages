# shellcheck shell=bash disable=SC2154,SC2016

set -euo pipefail
shopt -s nullglob

if ! zfs list -H -o name "$dataset" >/dev/null 2>&1; then
  zfs create -o mountpoint="$dir" -o compression=lz4 -o atime=off "$dataset"
fi
[[ $(zfs get -H -o value mounted "$dataset") == yes ]] || zfs mount "$dataset"

scopes=(public internal)
protected=$dir/public/protected

chown root:root "$dir"
chmod 0755 "$dir"
for scope in "${scopes[@]}"; do
  install -d -o root -g root -m 0755 "$dir/$scope" "$dir/$scope/users"
  # Everyone claims names here; the sticky bit keeps people from removing others' links.
  install -d -o root -g pages -m 1775 "$dir/$scope/names"
  install -d -o root -g pages -m 1771 "$dir/$scope/previews"
done
# Markers for Anubis, one per site; sticky like names, so people only remove their own.
install -d -o root -g pages -m 1775 "$protected"

: "${users:?}" "${taken:?}" "${default_quota:?}"
if ! jq -e 'type == "object"' "$users" >/dev/null 2>&1; then
  echo "$users is missing or not a JSON object; nothing changed." >&2
  exit 1
fi
declare -A quota=() protect=() internal=()
while IFS=$'\t' read -r person q a i; do
  quota[$person]=$q
  protect[$person]=$a
  internal[$person]=$i
done < <(jq -r --arg dq "$default_quota" '
    to_entries[]
    | select((.key | test("^[a-z][a-z0-9]{1,19}$")) and (.value | type) == "object")
    | ((.value.quota // $dq) | tostring) as $q
    | select($q | test("^[0-9]+$"))
    | [.key, $q, (.value.anubis == true), (.value.internal == true)]
    | @tsv' "$users")

allowed() {
  [[ -v quota[$2] ]] && [[ $1 == public || ${internal[$2]} == true ]]
}

pages_gid=$(getent group pages | cut -d: -f3)
for person in "${!quota[@]}"; do
  account=pages-$person
  groups=
  [[ ${internal[$person]} != true ]] || groups=pages-internal
  if ! getent passwd "$account" >/dev/null; then
    useradd --system --gid pages ${groups:+--groups "$groups"} --home-dir "$dir/public/users/$person" --no-create-home --shell "$shell" "$account"
    echo "Created $account"
  else
    usermod --groups "$groups" --shell "$shell" "$account"
    [[ $(getent passwd "$account" | cut -d: -f6) == "$dir/public/users/$person" ]] ||
      usermod --home "$dir/public/users/$person" "$account"
  fi
done
while IFS=: read -r account _ _ gid _; do
  [[ $gid == "$pages_gid" && $account == pages-* ]] || continue
  [[ -v quota[${account#pages-}] ]] && continue
  userdel "$account"
  echo "Removed $account"
done < <(getent passwd)

printf '%s\n' "${!quota[@]}" | LC_ALL=C sort >"$taken.new"
chmod 0644 "$taken.new"
mv -f "$taken.new" "$taken"

for person in "${!quota[@]}"; do
  for scope in "${scopes[@]}"; do
    allowed "$scope" "$person" || continue
    home=$dir/$scope/users/$person
    # Only Caddy may enter besides the owner; files are world-readable but unreachable.
    install -d -o "pages-$person" -g caddy -m 0750 "$home"
    [[ $(stat -c %U "$home") == "pages-$person" ]] || chown -R "pages-$person" "$home"
  done
  zfs set "userquota@pages-$person=${quota[$person]}M" "$dataset"
done

owner() {
  local target
  target=$(readlink "$dir/$1/names/$2")
  target=${target#../users/}
  echo "${target%%/*}"
}

# Moves a site with its name and preview to another person.
take_over() {
  local scope=$1 name=$2 from=$3 to=$4 users=$dir/$1/users names=$dir/$1/names link
  if [[ -e $users/$to/$name ]]; then
    echo "Cannot take over $name: $users/$to/$name exists" >&2
    return
  fi
  if [[ -d $users/$from/$name ]]; then
    mv -T "$users/$from/$name" "$users/$to/$name"
    chown -R "pages-$to:pages" "$users/$to/$name"
  fi
  ln -sfn "../users/$to/$name" "$names/.$name.new"
  mv -T "$names/.$name.new" "$names/$name"
  chown -h "pages-$to:pages" "$names/$name"
  for link in "$dir/$scope/previews"/*; do
    if [[ -L $link && $(readlink "$link") == "$users/$from/$name/staging" ]]; then
      ln -sfn "$users/$to/$name/staging" "$link.new"
      mv -T "$link.new" "$link"
      chown -h "pages-$to:pages" "$link"
    fi
  done
  echo "Took over $scope $name from $from for $to"
}

for name in "${adopt[@]}"; do
  for scope in "${scopes[@]}"; do
    [[ -L $dir/$scope/names/$name ]] || continue
    allowed "$scope" "$adopt_to" || continue
    from=$(owner "$scope" "$name")
    [[ $from == "$adopt_to" ]] || take_over "$scope" "$name" "$from" "$adopt_to"
  done
done

# People removed from the configuration, or no longer internal, lose those sites, names and previews.
for scope in "${scopes[@]}"; do
  for folder in "$dir/$scope/users"/*/; do
    person=${folder%/}
    person=${person##*/}
    allowed "$scope" "$person" && continue
    for link in "$dir/$scope/names"/*; do
      if [[ -L $link && $(readlink "$link") == "../users/$person/"* ]]; then
        rm -f "$link"
      fi
    done
    for link in "$dir/$scope/previews"/*; do
      if [[ -L $link && $(readlink "$link") == "$dir/$scope/users/$person/"* ]]; then
        rm -f "$link"
      fi
    done
    rm -rf "${dir:?}/$scope/users/$person"
    echo "Deleted the $scope sites of $person"
  done
done

# Anubis markers follow the current owner's choice; markers of names nobody holds go away.
for link in "$dir/public/names"/*; do
  [[ -L $link ]] || continue
  name=${link##*/}
  person=$(owner public "$name")
  if [[ ${protect[$person]-false} == true ]]; then
    [[ -e $protected/$name ]] || : >"$protected/$name"
    chown "pages-$person:pages" "$protected/$name"
    chmod 0644 "$protected/$name"
  else
    rm -f "$protected/$name"
  fi
done
for marker in "$protected"/*; do
  [[ -L $dir/public/names/${marker##*/} ]] || rm -f "$marker"
done
