use std::fs;
use std::io::Write;
use std::path::Path;
use std::process::ChildStdin;

use chrono::{Local, TimeZone};
use serde_json::{Deserializer, Value};

use crate::App;
use crate::ssh::Out;
use crate::util::{Fail, Res, check_person, confirm, die, say, valid_key};

fn text<'a>(request: &'a Value, field: &str) -> &'a str {
    request.get(field).and_then(Value::as_str).unwrap_or("")
}

fn local_time(seconds: f64) -> String {
    Local
        .timestamp_opt(seconds.trunc() as i64, 0)
        .single()
        .map(|time| time.format("%d.%m.%Y %H:%M").to_string())
        .unwrap_or_default()
}

fn describe(request: &Value) -> String {
    let mut out = format!(
        "{}  {}",
        text(request, "name"),
        local_time(request.get("time").and_then(Value::as_f64).unwrap_or(0.0))
    );
    let email = text(request, "email");
    if !email.is_empty() {
        out.push_str(&format!("  <{email}>"));
    }
    if wants_anubis(request) {
        out.push_str("  [Anubis]");
    }
    out.push_str(&format!("\n  {}\n", text(request, "key")));
    let message = text(request, "message");
    if !message.is_empty() {
        out.push_str(&format!("  {}\n", message.replace('\n', "\n  ")));
    }
    out
}

fn wants_anubis(request: &Value) -> bool {
    matches!(request.get("anubis"), Some(Value::Bool(true)))
        || request.get("anubis").and_then(Value::as_str) == Some("true")
}

pub fn requests(app: &App, args: &[String]) -> Res {
    if !args.is_empty() {
        return Err(app.cfg.usage());
    }
    let all = app.admin(&["pages-admin", "requests"], Out::Capture)?;
    if all.trim().is_empty() {
        say("No open requests.");
        return Ok(());
    }
    for request in Deserializer::from_str(&all).into_iter::<Value>() {
        let request =
            request.map_err(|error| die(format!("A request is not valid JSON: {error}")))?;
        say(&describe(&request));
    }
    Ok(())
}

fn person_command(app: &App, command: &str, args: &[String]) -> Res {
    if app.cfg.admin_host.is_empty() || args.len() != 1 {
        return Err(app.cfg.usage());
    }
    check_person(&args[0])?;
    app.admin(&["pages-admin", command, &args[0]], Out::Inherit)?;
    Ok(())
}

pub fn approve(app: &App, args: &[String]) -> Res {
    person_command(app, "approve", args)
}

pub fn reject(app: &App, args: &[String]) -> Res {
    person_command(app, "reject", args)
}

pub fn revoke(app: &App, args: &[String]) -> Res {
    if app.cfg.admin_host.is_empty() || args.len() != 1 {
        return Err(app.cfg.usage());
    }
    check_person(&args[0])?;
    if !confirm(&format!(
        "Revoke {}? Their account, sites and previews are deleted.",
        args[0]
    )) {
        say("Aborted, nothing changed.");
        return Err(Fail(1));
    }
    person_command(app, "revoke", args)
}

pub fn rekey(app: &App, args: &[String]) -> Res {
    if app.cfg.admin_host.is_empty() || args.len() != 2 {
        return Err(app.cfg.usage());
    }
    let person = &args[0];
    check_person(person)?;
    let key = if Path::new(&args[1]).is_file() {
        fs::read_to_string(&args[1])
            .map_err(|error| die(format!("Cannot read {}: {error}", args[1])))?
            .lines()
            .next()
            .unwrap_or("")
            .trim()
            .to_string()
    } else {
        args[1].trim().to_string()
    };
    if !valid_key(&key) {
        return Err(die(format!("The key looks wrong: {key}")));
    }
    let send = |stdin: &mut ChildStdin| writeln!(stdin, "{key}");
    app.ssh.run(
        &app.cfg.admin_host,
        &["pages-admin", "rekey", person],
        Some(&send),
        Out::Inherit,
    )?;
    Ok(())
}
