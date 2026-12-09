mod admin;
mod archive;
mod internal;
mod ssh;
mod util;

use std::env;
use std::path::PathBuf;
use std::process::ExitCode;

use archive::Source;
use ssh::{Out, Ssh};
use util::{Fail, Res, check_name, confirm, die, indent, say, table};

pub const VERSION: &str = env!("CARGO_PKG_VERSION");

pub struct Config {
    host: String,
    admin_host: String,
    requests: String,
    users_file: String,
    internal_domain: String,
    public_domain: String,
    static_domain: String,
    sites: String,
    previews: String,
    reserved: String,
}

fn var(name: &str, default: &str) -> String {
    env::var(name)
        .ok()
        .filter(|value| !value.is_empty())
        .unwrap_or_else(|| default.to_string())
}

impl Config {
    fn from_env() -> Config {
        Config {
            host: var("PAGES_HOST", "pages.schnellmanns.ch"),
            admin_host: var("PAGES_ADMIN_HOST", ""),
            requests: var("PAGES_REQUESTS", "/var/lib/pages-requests"),
            users_file: var("PAGES_USERS_FILE", ""),
            internal_domain: var("PAGES_INTERNAL_DOMAIN", ""),
            public_domain: var("PAGES_DOMAIN", "pages.schnellmanns.ch"),
            static_domain: var("PAGES_STATIC_DOMAIN", "static.schnellmanns.ch"),
            sites: var("PAGES_SITES", "/srv/sites"),
            previews: var("PAGES_PREVIEWS", "/srv/static"),
            reserved: var("PAGES_RESERVED", "/etc/homelab/reserved-sites"),
        }
    }

    fn has_internal(&self) -> bool {
        !self.admin_host.is_empty() && !self.internal_domain.is_empty()
    }

    fn usage(&self) -> Fail {
        let mut text = String::from(
            "Usage:\n  pages deploy [--staging] [--named] <name> <folder|file.html>\n  pages release <name>\n  pages list | pages ls\n  pages rotate [--named] <name>\n  pages remove <name>\n  pages --version\n",
        );
        if !self.admin_host.is_empty() {
            text.push_str("  pages requests\n  pages approve <person>\n  pages reject <person>\n");
        }
        text.push_str(
            "\n--staging uploads to a secret preview URL; 'pages release' publishes it.\n--named uses the site name as preview id instead of a random one.\n",
        );
        if self.has_internal() {
            text.push_str(&format!(
                "\nSites are internal by default: https://<name>.{} (LAN and tailnet).\n--public works with deploy, release, rotate and remove and publishes at\nhttps://<name>.{} instead. list shows both.\n",
                self.internal_domain, self.public_domain
            ));
        }
        eprint!("{text}");
        Fail(2)
    }
}

pub struct App {
    cfg: Config,
    ssh: Ssh,
    public_flag: &'static str,
}

impl App {
    fn remote(&self, args: &[&str], out: Out) -> Res<String> {
        self.ssh.run(&self.cfg.host, args, None, out)
    }

    fn admin(&self, args: &[&str], out: Out) -> Res<String> {
        if self.cfg.admin_host.is_empty() {
            return Err(self.cfg.usage());
        }
        self.ssh.run(&self.cfg.admin_host, args, None, out)
    }

    fn admin_ok(&self, args: &[&str]) -> bool {
        !self.cfg.admin_host.is_empty()
            && self
                .ssh
                .run(&self.cfg.admin_host, args, None, Out::Inherit)
                .is_ok()
    }

    fn outdated(&self) -> Fail {
        die(format!(
            "Unexpected answer from the server. Get the current pages from https://{}/pages (this is {VERSION}).",
            self.cfg.public_domain
        ))
    }
}

pub struct Deploy {
    staging: bool,
    named: bool,
    name: String,
    source: Source,
}

fn deploy_args(app: &App, args: &[String]) -> Res<Deploy> {
    let mut staging = false;
    let mut named = false;
    let mut rest: Vec<String> = Vec::new();
    let mut iter = args.iter();
    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "--staging" => staging = true,
            "--named" => named = true,
            "--" => {
                rest.extend(iter.by_ref().cloned());
                break;
            }
            other if other.starts_with('-') => return Err(app.cfg.usage()),
            other => rest.push(other.to_string()),
        }
    }
    if rest.len() != 2 {
        return Err(app.cfg.usage());
    }
    let name = rest[0].clone();
    check_name(&name)?;
    if named && !staging {
        return Err(die(
            "--named only applies to previews, use it with --staging.",
        ));
    }
    let source = Source::open(&rest[1])?;
    Ok(Deploy {
        staging,
        named,
        name,
        source,
    })
}

fn rotate_args(app: &App, args: &[String]) -> Res<(bool, String)> {
    let mut named = false;
    let mut name: Option<String> = None;
    for arg in args {
        if arg == "--named" {
            named = true;
        } else if arg.starts_with('-') || name.is_some() {
            return Err(app.cfg.usage());
        } else {
            name = Some(arg.clone());
        }
    }
    let name = name.ok_or_else(|| app.cfg.usage())?;
    check_name(&name)?;
    Ok((named, name))
}

fn flag(value: bool) -> &'static str {
    if value { "1" } else { "0" }
}

fn cmd_deploy(app: &App, args: &[String]) -> Res {
    let d = deploy_args(app, args)?;
    let target = if d.staging { "staging" } else { "live" };
    let answer = app
        .remote(&["prepare", &d.name, target], Out::Capture)
        .map_err(|_| Fail(1))?;
    let first = answer.lines().next().unwrap_or("").trim();
    let (max, live_url) = match first.split_once(char::is_whitespace) {
        Some((max, rest)) => (max, rest.trim()),
        None => (first, ""),
    };
    if max.is_empty() || !max.bytes().all(|b| b.is_ascii_digit()) {
        return Err(app.outdated());
    }
    let max_mib: u64 = max.parse().map_err(|_| app.outdated())?;
    let files = d.source.files()?;
    let big = archive::larger_than(&d.source, &files, max_mib.saturating_mul(1024 * 1024));
    if !big.is_empty() {
        return Err(die(format!(
            "Files larger than {max_mib} MiB are not accepted:\n{}",
            big.join("\n")
        )));
    }

    app.ssh.run(
        &app.cfg.host,
        &["upload", &d.name, target],
        Some(&|w| archive::write_tar(&files, w)),
        Out::Indent,
    )?;

    if d.staging {
        let preview = app.remote(&["preview", &d.name, flag(d.named), "0"], Out::Capture)?;
        say(&format!("Preview: {preview}"));
        say(&format!(
            "Publish with: pages release{} {}",
            app.public_flag, d.name
        ));
    } else {
        say(&format!("Live: {live_url}"));
    }
    Ok(())
}

fn cmd_release(app: &App, args: &[String]) -> Res {
    if args.len() != 1 {
        return Err(app.cfg.usage());
    }
    let name = &args[0];
    check_name(name)?;
    let changes = app.remote(&["diff", name], Out::Capture)?;
    if changes.is_empty() {
        say("Live already matches the preview.");
        return Ok(());
    }
    let url = format!("https://{name}.{}/", app.cfg.public_domain);
    say(&format!("These changes will go live at {url}:"));
    indent(&changes);
    if !confirm(&format!("Publish to {url}?")) {
        return Err(die("Aborted, nothing published."));
    }
    let live = app.remote(&["release", name], Out::Capture)?;
    say(&format!("Live: {live}"));
    Ok(())
}

fn cmd_list(app: &App, args: &[String]) -> Res {
    if !args.is_empty() {
        return Err(app.cfg.usage());
    }
    let rows = app.remote(&["list"], Out::Capture)?;
    let mut table_rows = vec![vec![
        "NAME".to_string(),
        "LIVE CHANGED".to_string(),
        "SIZE".to_string(),
        "LIVE".to_string(),
        "PREVIEW".to_string(),
    ]];
    let mut quota = None;
    for line in rows.lines().filter(|line| !line.is_empty()) {
        let mut fields: Vec<String> = line.splitn(5, '\t').map(str::to_string).collect();
        fields.resize(5, String::new());
        if fields[0] == "quota" {
            quota = Some(format!("Used {} of {}.", fields[1], fields[2]));
        } else {
            table_rows.push(fields);
        }
    }
    if table_rows.len() > 1 {
        say(&table(&table_rows));
    } else {
        say("No sites yet.");
    }
    if let Some(quota) = quota {
        say(&quota);
    }
    Ok(())
}

fn cmd_rotate(app: &App, args: &[String]) -> Res {
    let (named, name) = rotate_args(app, args)?;
    let preview = app.remote(&["preview", &name, flag(named), "1"], Out::Capture)?;
    say(&format!("Preview: {preview}"));
    say("The previous preview URL no longer works.");
    Ok(())
}

fn cmd_remove(app: &App, args: &[String]) -> Res {
    if args.len() != 1 {
        return Err(app.cfg.usage());
    }
    let name = &args[0];
    check_name(name)?;
    if !confirm(&format!(
        "Remove https://{name}.{}/ with its preview?",
        app.cfg.public_domain
    )) {
        return Err(die("Aborted, nothing removed."));
    }
    app.remote(&["remove", name], Out::Inherit)?;
    say(&format!("Removed {name}."));
    Ok(())
}

fn list_both(app: &App, args: &[String]) -> Res {
    say(&format!("Public (*.{}):", app.cfg.public_domain));
    cmd_list(app, args)?;
    say("");
    say(&format!("Internal (*.{}):", app.cfg.internal_domain));
    internal::list(app, args)
}

fn run(app: &App, command: &str, args: &[String], public: bool) -> Res {
    match (public, command) {
        (_, "requests") => admin::requests(app, args),
        (_, "approve") => admin::approve(app, args),
        (_, "reject") => admin::reject(app, args),
        (_, "list" | "ls") if app.cfg.has_internal() => list_both(app, args),
        (true, "deploy") => cmd_deploy(app, args),
        (true, "release") => cmd_release(app, args),
        (true, "list" | "ls") => cmd_list(app, args),
        (true, "rotate") => cmd_rotate(app, args),
        (true, "remove") => cmd_remove(app, args),
        (false, "deploy") => internal::deploy(app, args),
        (false, "release") => internal::release(app, args),
        (false, "rotate") => internal::rotate(app, args),
        (false, "remove") => internal::remove(app, args),
        _ => Err(app.cfg.usage()),
    }
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args_os()
        .skip(1)
        .map(|arg| arg.to_string_lossy().into_owned())
        .collect();
    let cfg = Config::from_env();
    let Some(command) = args.first().cloned() else {
        return ExitCode::from(cfg.usage().0 as u8);
    };
    if command == "--version" {
        say(&format!("pages {VERSION}"));
        return ExitCode::SUCCESS;
    }

    let rest: Vec<String> = args[1..]
        .iter()
        .filter(|arg| *arg != "--public")
        .cloned()
        .collect();
    let mut public = rest.len() != args.len() - 1;
    let public_flag = if cfg.has_internal() {
        " --public"
    } else {
        public = true;
        ""
    };

    let app = App {
        cfg,
        ssh: Ssh::new(),
        public_flag,
    };
    let code = match run(&app, &command, &rest, public) {
        Ok(()) => 0,
        Err(Fail(code)) => code,
    };
    app.ssh.cleanup();
    ExitCode::from(u8::try_from(code).unwrap_or(1))
}

pub fn temp_name(prefix: &str) -> PathBuf {
    use std::time::{SystemTime, UNIX_EPOCH};
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.subsec_nanos())
        .unwrap_or(0);
    PathBuf::from(format!("{prefix}{:x}{:x}", std::process::id(), nanos))
}
