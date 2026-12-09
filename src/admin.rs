use std::fs;
use std::path::Path;

use chrono::{Local, TimeZone};
use serde_json::{Deserializer, Value};

use crate::App;
use crate::ssh::Out;
use crate::util::{Res, check_person, die, say, valid_key};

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
    let all = app.admin(
        &[&format!(
            "cat {}/*.json 2>/dev/null || true",
            app.cfg.requests
        )],
        Out::Capture,
    )?;
    if all.is_empty() {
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

fn insert_before_closing_brace(content: &str, block: &str) -> String {
    let lines: Vec<&str> = content.lines().collect();
    let last = lines
        .iter()
        .rposition(|line| line.starts_with('}'))
        .unwrap_or(0);
    let mut out = String::new();
    for line in &lines[..last] {
        out.push_str(line);
        out.push('\n');
    }
    out.push_str(block);
    out.push('\n');
    for line in &lines[last..] {
        out.push_str(line);
        out.push('\n');
    }
    out
}

pub fn approve(app: &App, args: &[String]) -> Res {
    if app.cfg.admin_host.is_empty() || args.len() != 1 {
        return Err(app.cfg.usage());
    }
    let person = &args[0];
    check_person(person)?;
    let users_file = &app.cfg.users_file;
    if users_file.is_empty() || !Path::new(users_file).is_file() {
        return Err(die("PAGES_USERS_FILE is not set."));
    }
    let users = fs::read_to_string(users_file)
        .map_err(|error| die(format!("Cannot read {users_file}: {error}")))?;
    if users
        .lines()
        .any(|line| line.starts_with(&format!("  {person} = ")))
    {
        return Err(die(format!("{person} is already in {users_file}.")));
    }
    let requests = &app.cfg.requests;
    let raw = app
        .admin(&[&format!("cat {requests}/{person}.json")], Out::Capture)
        .map_err(|_| die(format!("No request from {person}.")))?;
    let request: Value = serde_json::from_str(&raw).map_err(|error| {
        die(format!(
            "The request of {person} is not valid JSON: {error}"
        ))
    })?;
    let key = request
        .get("key")
        .map(|key| key.as_str().map_or_else(|| key.to_string(), str::to_string))
        .unwrap_or_else(|| "null".to_string());
    if !valid_key(&key) {
        return Err(die(format!("The key of {person} looks wrong: {key}")));
    }
    let block = if wants_anubis(&request) {
        format!("  {person} = {{\n    key = \"{key}\";\n    anubis = true;\n  }};")
    } else {
        format!("  {person} = {{\n    key = \"{key}\";\n  }};")
    };
    let new_path = format!("{users_file}.new");
    fs::write(&new_path, insert_before_closing_brace(&users, &block))
        .and_then(|()| fs::rename(&new_path, users_file))
        .map_err(|error| die(format!("Cannot write {users_file}: {error}")))?;

    if text(&request, "email").is_empty() {
        app.admin(&[&format!("rm -f {requests}/{person}.json")], Out::Inherit)?;
        say(&format!(
            "Added {person} to {users_file}; commit and deploy to give access (no e-mail on file, tell {person} yourself)."
        ));
    } else {
        app.admin(
            &[&format!(
                "mv {requests}/{person}.json {requests}/{person}.approved"
            )],
            Out::Inherit,
        )?;
        say(&format!(
            "Added {person} to {users_file}; commit and deploy, then {person} gets an e-mail."
        ));
    }
    Ok(())
}

pub fn reject(app: &App, args: &[String]) -> Res {
    if args.len() != 1 {
        return Err(app.cfg.usage());
    }
    let person = &args[0];
    check_person(person)?;
    app.admin(
        &[&format!("rm {}/{person}.json", app.cfg.requests)],
        Out::Inherit,
    )
    .map_err(|fail| {
        if fail.0 == 2 && app.cfg.admin_host.is_empty() {
            fail
        } else {
            die(format!("No request from {person}."))
        }
    })?;
    say(&format!("Rejected {person}."));
    Ok(())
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
    let users_file = &app.cfg.users_file;
    if users_file.is_empty() || !Path::new(users_file).is_file() {
        return Err(die("PAGES_USERS_FILE is not set."));
    }
    let users = fs::read_to_string(users_file)
        .map_err(|error| die(format!("Cannot read {users_file}: {error}")))?;
    let start = format!("  {person} = {{");
    let mut inside = false;
    let mut replaced = false;
    let mut out = String::new();
    for line in users.lines() {
        if line == start {
            inside = true;
        } else if inside && line.starts_with("  }") {
            inside = false;
        } else if inside && !replaced && line.starts_with("    key = \"") {
            out.push_str(&format!("    key = \"{key}\";\n"));
            replaced = true;
            continue;
        }
        out.push_str(line);
        out.push('\n');
    }
    if !replaced {
        return Err(die(format!("{person} is not in {users_file}.")));
    }
    let new_path = format!("{users_file}.new");
    fs::write(&new_path, out)
        .and_then(|()| fs::rename(&new_path, users_file))
        .map_err(|error| die(format!("Cannot write {users_file}: {error}")))?;
    say(&format!(
        "Replaced the key of {person} in {users_file}; commit and deploy."
    ));
    Ok(())
}
