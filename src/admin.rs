use std::fs;
use std::path::Path;

use chrono::{Local, TimeZone};
use serde_json::{Deserializer, Map, Value};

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

fn users_file(app: &App) -> Res<&str> {
    let users_file = app.cfg.users_file.as_str();
    if users_file.is_empty() || !Path::new(users_file).is_file() {
        return Err(die("PAGES_USERS_FILE is not set."));
    }
    Ok(users_file)
}

fn read_users(users_file: &str) -> Res<Map<String, Value>> {
    let content = fs::read_to_string(users_file)
        .map_err(|error| die(format!("Cannot read {users_file}: {error}")))?;
    match serde_json::from_str(&content) {
        Ok(Value::Object(users)) => Ok(users),
        Ok(_) => Err(die(format!("{users_file} is not a JSON object."))),
        Err(error) => Err(die(format!("{users_file} is not valid JSON: {error}"))),
    }
}

fn write_users(users_file: &str, users: Map<String, Value>) -> Res {
    let mut content = serde_json::to_string_pretty(&Value::Object(users))
        .map_err(|error| die(format!("Cannot write {users_file}: {error}")))?;
    content.push('\n');
    let new_path = format!("{users_file}.new");
    fs::write(&new_path, content)
        .and_then(|()| fs::rename(&new_path, users_file))
        .map_err(|error| die(format!("Cannot write {users_file}: {error}")))
}

pub fn approve(app: &App, args: &[String]) -> Res {
    if app.cfg.admin_host.is_empty() || args.len() != 1 {
        return Err(app.cfg.usage());
    }
    let person = &args[0];
    check_person(person)?;
    let users_file = users_file(app)?;
    let mut users = read_users(users_file)?;
    if users.contains_key(person) {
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
    let mut user = Map::new();
    user.insert("key".to_string(), Value::String(key));
    if wants_anubis(&request) {
        user.insert("anubis".to_string(), Value::Bool(true));
    }
    users.insert(person.to_string(), Value::Object(user));
    write_users(users_file, users)?;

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
    let users_file = users_file(app)?;
    let mut users = read_users(users_file)?;
    let Some(Value::Object(user)) = users.get_mut(person) else {
        return Err(die(format!("{person} is not in {users_file}.")));
    };
    user.insert("key".to_string(), Value::String(key));
    write_users(users_file, users)?;
    say(&format!(
        "Replaced the key of {person} in {users_file}; commit and deploy."
    ));
    Ok(())
}
