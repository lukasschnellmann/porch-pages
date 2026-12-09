use crate::archive;
use crate::ssh::Out;
use crate::util::{Res, check_name, confirm, die, indent, say, table};
use crate::{App, deploy_args, flag, rotate_args};

const PREVIEW_ID: &str = r#"set -eu
name=$1 named=$2 rotate=$3 previews=$4
target=../sites/$name/staging
current=
for link in "$previews"/*; do
  if [ -L "$link" ] && [ "$(readlink "$link")" = "$target" ]; then
    current=$(basename "$link")
  fi
done
if [ -n "$current" ] && [ "$rotate" = 0 ] && { [ "$named" = 0 ] || [ "$current" = "$name" ]; }; then
  echo "$current"
  exit 0
fi
if [ "$named" = 1 ]; then
  id=$name
else
  id=$(head -c 16 /dev/urandom | base32 | tr -d = | tr A-Z a-z)
fi
if [ -e "$previews/$id" ] && [ "$id" != "$current" ]; then
  echo "The preview id '$id' is taken by another site." >&2
  exit 1
fi
ln -sfn "$target" "$previews/.$id.new"
mv -T "$previews/.$id.new" "$previews/$id"
if [ -n "$current" ] && [ "$current" != "$id" ]; then
  rm "$previews/$current"
fi
echo "$id"
"#;

const LIB: &str = r#"set -eu
changes() {
  old=$1 new=$2
  {
    (cd "$new" && find . -type f)
    if [ -d "$old" ]; then (cd "$old" && find . -type f); fi
  } | sed 's|^\./||' | LC_ALL=C sort -u | while IFS= read -r file; do
    if [ ! -f "$old/$file" ]; then
      echo "+ $file"
    elif [ ! -f "$new/$file" ]; then
      echo "- $file"
    elif ! cmp -s "$old/$file" "$new/$file"; then
      echo "* $file"
    fi
  done
}
swap() {
  new=$1 dest=$2
  if [ ! -d "$dest" ]; then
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
install() {
  chmod -R u=rwX,go=rX "$1"
  changes "$2" "$1"
  swap "$1" "$2"
}
pending() {
  changes "$1/live" "$1/staging"
}
release() {
  rm -rf "$1/.live.new"
  cp -R "$1/staging" "$1/.live.new"
  swap "$1/.live.new" "$1/live"
}"#;

const LIST: &str = r#"set -eu
shopt -s nullglob
sites=$1 previews=$2
cd "$sites"
for dir in */; do
  name=${dir%/}
  size=- changed=- id=-
  if [ -d "$name/live" ]; then
    size=$(du -sh "$name/live" | cut -f1)
    newest=$(find "$name/live" -type f -printf '%T@\n' | sort -n | tail -n 1)
    [ -n "$newest" ] && changed=$(date -d "@${newest%.*}" '+%d.%m.%Y %H:%M')
  fi
  for link in "$previews"/*; do
    if [ -L "$link" ] && [ "$(readlink "$link")" = "../sites/$name/staging" ]; then
      id=$(basename "$link")
    fi
  done
  printf '%s\t%s\t%s\t%s\n' "$name" "$changed" "$size" "$id"
done
"#;

const REMOVE: &str = r#"set -eu
name=$1 sites=$2 previews=$3
for link in "$previews"/*; do
  if [ -L "$link" ] && [ "$(readlink "$link")" = "../sites/$name/staging" ]; then
    rm "$link"
  fi
done
rm -rf "${sites:?}/$name"
"#;

fn script(app: &App, body: &str, args: &[&str], out: Out) -> Res<String> {
    let mut words = vec!["bash", "-s", "--"];
    words.extend_from_slice(args);
    let body = body.as_bytes();
    app.ssh.run(
        &app.cfg.admin_host,
        &words,
        Some(&|stdin| std::io::Write::write_all(stdin, body)),
        out,
    )
}

fn lib(app: &App, function: &str, args: &[&str], out: Out) -> Res<String> {
    script(app, &format!("{LIB}\n{function} \"$@\"\n"), args, out)
}

fn has_staging(app: &App, name: &str) -> bool {
    app.admin_ok(&["test", "-d", &format!("{}/{name}/staging", app.cfg.sites)])
}

fn preview_id(app: &App, name: &str, named: bool, rotate: bool) -> Res<String> {
    script(
        app,
        PREVIEW_ID,
        &[name, flag(named), flag(rotate), &app.cfg.previews],
        Out::Capture,
    )
}

pub fn deploy(app: &App, args: &[String]) -> Res {
    let d = deploy_args(app, args)?;
    let cfg = &app.cfg;
    if app.admin_ok(&["grep", "-qxF", &d.name, &cfg.reserved]) {
        return Err(die(format!("'{}' is taken by a homelab service.", d.name)));
    }
    let target = if d.staging { "staging" } else { "live" };
    if !d.staging && has_staging(app, &d.name) {
        return Err(die(format!(
            "'{0}' has a preview; deploy with --staging, then 'pages release {0}'.",
            d.name
        )));
    }

    let new = format!("{}/{}/.{target}.new", cfg.sites, d.name);
    app.admin(
        &["rm", "-rf", &new, "&&", "mkdir", "-p", &new],
        Out::Inherit,
    )?;
    let files = d.source.files()?;
    app.ssh.run(
        &cfg.admin_host,
        &["tar", "-xf", "-", "-C", &new, "--no-same-owner"],
        Some(&|stdin| archive::write_tar(&files, stdin)),
        Out::Inherit,
    )?;
    lib(
        app,
        "install",
        &[&new, &format!("{}/{}/{target}", cfg.sites, d.name)],
        Out::Indent,
    )?;

    if d.staging {
        let id = preview_id(app, &d.name, d.named, false)?;
        say(&format!("Preview: https://{}/{id}/", cfg.static_domain));
        say(&format!("Go live with: pages release {}", d.name));
    } else {
        say(&format!(
            "Live (internal): https://{}.{}/",
            d.name, cfg.internal_domain
        ));
    }
    Ok(())
}

pub fn release(app: &App, args: &[String]) -> Res {
    if args.len() != 1 {
        return Err(app.cfg.usage());
    }
    let name = &args[0];
    check_name(name)?;
    if !has_staging(app, name) {
        return Err(die(format!("'{name}' has no preview to release.")));
    }
    let site = format!("{}/{name}", app.cfg.sites);
    let changes = lib(app, "pending", &[&site], Out::Capture)?;
    if changes.is_empty() {
        say("Live already matches the preview.");
        return Ok(());
    }
    let url = format!("https://{name}.{}/", app.cfg.internal_domain);
    say(&format!("These changes will go live at {url}:"));
    indent(&changes);
    if !confirm(&format!("Release to {url}?")) {
        return Err(die("Aborted, nothing released."));
    }
    lib(app, "release", &[&site], Out::Inherit)?;
    say(&format!("Live (internal): {url}"));
    Ok(())
}

pub fn list(app: &App, args: &[String]) -> Res {
    if !args.is_empty() {
        return Err(app.cfg.usage());
    }
    let cfg = &app.cfg;
    let rows = script(app, LIST, &[&cfg.sites, &cfg.previews], Out::Capture)?;
    if rows.is_empty() {
        say("No internal sites yet.");
        return Ok(());
    }
    let mut table_rows = vec![vec![
        "NAME".to_string(),
        "LIVE CHANGED".to_string(),
        "SIZE".to_string(),
        "LIVE".to_string(),
        "PREVIEW".to_string(),
    ]];
    for line in rows.lines() {
        let mut fields: Vec<&str> = line.splitn(4, '\t').collect();
        fields.resize(4, "");
        let preview = if fields[3] == "-" {
            "-".to_string()
        } else {
            format!("https://{}/{}/", cfg.static_domain, fields[3])
        };
        table_rows.push(vec![
            fields[0].to_string(),
            fields[1].to_string(),
            fields[2].to_string(),
            format!("https://{}.{}/", fields[0], cfg.internal_domain),
            preview,
        ]);
    }
    say(&table(&table_rows));
    Ok(())
}

pub fn rotate(app: &App, args: &[String]) -> Res {
    let (named, name) = rotate_args(app, args)?;
    if !has_staging(app, &name) {
        return Err(die(format!("'{name}' has no preview.")));
    }
    let id = preview_id(app, &name, named, true)?;
    say(&format!("Preview: https://{}/{id}/", app.cfg.static_domain));
    say("The previous preview URL no longer works.");
    Ok(())
}

pub fn remove(app: &App, args: &[String]) -> Res {
    if args.len() != 1 {
        return Err(app.cfg.usage());
    }
    let name = &args[0];
    check_name(name)?;
    let cfg = &app.cfg;
    if !app.admin_ok(&["test", "-d", &format!("{}/{name}", cfg.sites)]) {
        return Err(die(format!("No internal site named '{name}'.")));
    }
    if !confirm(&format!(
        "Remove https://{name}.{}/ with its preview?",
        cfg.internal_domain
    )) {
        return Err(die("Aborted, nothing removed."));
    }
    script(
        app,
        REMOVE,
        &[name, &cfg.sites, &cfg.previews],
        Out::Inherit,
    )?;
    say(&format!("Removed {name}."));
    Ok(())
}
