mod admin;
mod archive;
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
            host: var("PAGES_HOST", ""),
            admin_host: var("PAGES_ADMIN_HOST", ""),
            requests: var("PAGES_REQUESTS", "/var/lib/pages-requests"),
            users_file: var("PAGES_USERS_FILE", ""),
        }
    }

    fn usage(&self) -> Fail {
        eprint!("{}", self.usage_text());
        Fail(2)
    }

    fn usage_text(&self) -> String {
        let mut text = String::from(
            "Usage:\n  pages deploy  <name> <folder|file.html>   go live directly\n  pages preview <name> <folder|file.html>   upload to the secret preview\n  pages release <name>                      preview goes live\n  pages rotate  <name>                      new preview URL\n  pages remove  <name>                      delete site and preview\n  pages list | pages ls\n  pages --version | pages --help\n",
        );
        if !self.admin_host.is_empty() {
            text.push_str(
                "  pages requests\n  pages approve <person>\n  pages reject <person>\n  pages rekey <person> <key|file.pub>\n",
            );
        }
        text.push_str(
            "\n--internal works with deploy, preview, release, rotate and remove: the internal site\n(LAN and tailnet), if your account may publish them.\nPAGES_HOST names the Host entry of your pages account in ~/.ssh/config.\n",
        );
        text
    }
}

pub struct App {
    cfg: Config,
    ssh: Ssh,
}

impl App {
    fn remote(&self, args: &[&str], out: Out) -> Res<String> {
        if self.cfg.host.is_empty() {
            return Err(die(
                "PAGES_HOST is not set. Set it to the Host of your pages account in ~/.ssh/config, for example: export PAGES_HOST=pages.example.com",
            ));
        }
        self.ssh.run(&self.cfg.host, args, None, out)
    }

    fn admin(&self, args: &[&str], out: Out) -> Res<String> {
        if self.cfg.admin_host.is_empty() {
            return Err(self.cfg.usage());
        }
        self.ssh.run(&self.cfg.admin_host, args, None, out)
    }

    fn outdated(&self) -> Fail {
        die(format!(
            "Unexpected answer from the server. Get the current pages from https://github.com/lukasschnellmann/porch-pages/releases/latest (this is {VERSION})."
        ))
    }
}

struct Site {
    scope: &'static str,
    flag: &'static str,
    args: Vec<String>,
}

fn site_args(app: &App, args: &[String], count: usize) -> Res<Site> {
    let mut internal = false;
    let mut rest: Vec<String> = Vec::new();
    let mut iter = args.iter();
    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "--internal" => internal = true,
            "--" => {
                rest.extend(iter.by_ref().cloned());
                break;
            }
            other if other.starts_with('-') => return Err(app.cfg.usage()),
            other => rest.push(other.to_string()),
        }
    }
    if rest.len() != count {
        return Err(app.cfg.usage());
    }
    check_name(&rest[0])?;
    Ok(Site {
        scope: if internal { "internal" } else { "public" },
        flag: if internal { " --internal" } else { "" },
        args: rest,
    })
}

fn cmd_upload(app: &App, args: &[String], target: &str) -> Res {
    let site = site_args(app, args, 2)?;
    let name = site.args[0].as_str();
    let source = Source::open(&site.args[1])?;
    let answer = app
        .remote(&["prepare", site.scope, name, target], Out::Capture)
        .map_err(|_| Fail(1))?;
    let max = answer.lines().next().unwrap_or("").trim();
    if max.is_empty() || !max.bytes().all(|b| b.is_ascii_digit()) {
        return Err(app.outdated());
    }
    let max_mib: u64 = max.parse().map_err(|_| app.outdated())?;
    let files = source.files()?;
    let big = archive::larger_than(&source, &files, max_mib.saturating_mul(1024 * 1024));
    if !big.is_empty() {
        return Err(die(format!(
            "Files larger than {max_mib} MiB are not accepted:\n{}",
            big.join("\n")
        )));
    }
    app.ssh.run(
        &app.cfg.host,
        &["upload", site.scope, name, target],
        Some(&|w| archive::write_tar(&files, w)),
        Out::Indent,
    )?;
    if target == "preview" {
        let preview = app.remote(&["preview", site.scope, name, "0"], Out::Capture)?;
        say(&format!("Preview: {preview}"));
        say(&format!("Go live with: pages release{} {name}", site.flag));
    } else {
        let live = app.remote(&["url", site.scope, name], Out::Capture)?;
        say(&format!("Live: {live}"));
    }
    Ok(())
}

fn cmd_release(app: &App, args: &[String]) -> Res {
    let site = site_args(app, args, 1)?;
    let name = site.args[0].as_str();
    let url = app.remote(&["url", site.scope, name], Out::Capture)?;
    let changes = app.remote(&["diff", site.scope, name], Out::Capture)?;
    if changes.is_empty() {
        say("Live already matches the preview.");
        return Ok(());
    }
    say(&format!("These changes will go live at {url}:"));
    indent(&changes);
    if !confirm(&format!("Publish to {url}?")) {
        return Err(die("Aborted, nothing published."));
    }
    let live = app.remote(&["release", site.scope, name], Out::Capture)?;
    say(&format!("Live: {live}"));
    Ok(())
}

fn cmd_rotate(app: &App, args: &[String]) -> Res {
    let site = site_args(app, args, 1)?;
    let preview = app.remote(&["preview", site.scope, &site.args[0], "1"], Out::Capture)?;
    say(&format!("Preview: {preview}"));
    say("The previous preview URL no longer works.");
    Ok(())
}

fn cmd_remove(app: &App, args: &[String]) -> Res {
    let site = site_args(app, args, 1)?;
    let name = site.args[0].as_str();
    let url = app.remote(&["url", site.scope, name], Out::Capture)?;
    if !confirm(&format!("Remove {url} with its preview?")) {
        return Err(die("Aborted, nothing removed."));
    }
    app.remote(&["remove", site.scope, name], Out::Inherit)?;
    say(&format!("Removed {name}."));
    Ok(())
}

fn cmd_list(app: &App, args: &[String]) -> Res {
    if !args.is_empty() {
        return Err(app.cfg.usage());
    }
    let rows = app.remote(&["list"], Out::Capture)?;
    let mut table_rows = vec![
        ["NAME", "KIND", "CHANGED", "SIZE", "LIVE", "PREVIEW"]
            .map(str::to_string)
            .to_vec(),
    ];
    let mut quota = None;
    for line in rows.lines().filter(|line| !line.is_empty()) {
        let mut fields: Vec<String> = line.splitn(6, '\t').map(str::to_string).collect();
        if fields[0] == "quota" {
            fields.resize(3, String::new());
            quota = Some(format!("Used {} of {}.", fields[1], fields[2]));
        } else {
            fields.resize(6, String::new());
            fields.swap(0, 1);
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

fn run(app: &App, command: &str, args: &[String]) -> Res {
    match command {
        "deploy" => cmd_upload(app, args, "live"),
        "preview" => cmd_upload(app, args, "preview"),
        "release" => cmd_release(app, args),
        "rotate" => cmd_rotate(app, args),
        "remove" => cmd_remove(app, args),
        "list" | "ls" => cmd_list(app, args),
        "requests" => admin::requests(app, args),
        "approve" => admin::approve(app, args),
        "reject" => admin::reject(app, args),
        "rekey" => admin::rekey(app, args),
        _ => {
            eprintln!("Unknown command '{command}'.");
            Err(app.cfg.usage())
        }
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
    if matches!(command.as_str(), "--help" | "-h" | "help") {
        print!("{}", cfg.usage_text());
        return ExitCode::SUCCESS;
    }
    if command == "--version" {
        say(&format!("pages {VERSION}"));
        return ExitCode::SUCCESS;
    }
    let app = App {
        cfg,
        ssh: Ssh::new(),
    };
    let code = match run(&app, &command, &args[1..]) {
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
