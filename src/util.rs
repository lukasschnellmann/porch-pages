use std::env;
use std::fs::File;
use std::io::{self, BufRead, BufReader, IsTerminal, Write};

pub struct Fail(pub i32);
pub type Res<T = ()> = Result<T, Fail>;

pub fn die(message: impl AsRef<str>) -> Fail {
    eprintln!("{}", message.as_ref());
    Fail(1)
}

pub fn say(line: &str) {
    let mut out = io::stdout().lock();
    let _ = writeln!(out, "{line}");
    let _ = out.flush();
}

pub fn indent(text: &str) {
    for line in text.lines() {
        say(&format!("  {line}"));
    }
}

fn lower_alnum(c: char) -> bool {
    c.is_ascii_lowercase() || c.is_ascii_digit()
}

pub fn check_name(name: &str) -> Res {
    let valid = !name.is_empty()
        && name.chars().count() <= 63
        && name
            .split('-')
            .all(|part| !part.is_empty() && part.chars().all(lower_alnum));
    if valid {
        Ok(())
    } else {
        Err(die(format!(
            "Invalid name '{name}': lowercase letters, digits and single dashes only."
        )))
    }
}

pub fn check_person(person: &str) -> Res {
    let mut chars = person.chars();
    let valid = matches!(chars.next(), Some(c) if c.is_ascii_lowercase())
        && (2..=20).contains(&person.chars().count())
        && chars.all(lower_alnum);
    if valid {
        Ok(())
    } else {
        Err(die(format!("Invalid person '{person}'.")))
    }
}

pub fn valid_key(key: &str) -> bool {
    let Some(rest) = key.strip_prefix("ssh-ed25519 ") else {
        return false;
    };
    let (data, comment) = match rest.split_once(' ') {
        Some((data, comment)) => (data, Some(comment)),
        None => (rest, None),
    };
    let body = data.trim_end_matches('=');
    let padding = data.len() - body.len();
    let data_ok = !body.is_empty()
        && padding <= 2
        && body
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '+' || c == '/');
    let comment_ok = comment.is_none_or(|comment| {
        (1..=64).contains(&comment.chars().count())
            && comment
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || "@._+-".contains(c))
    });
    data_ok && comment_ok
}

pub fn table(rows: &[Vec<String>]) -> String {
    let columns = rows.iter().map(Vec::len).max().unwrap_or(0);
    let widths: Vec<usize> = (0..columns)
        .map(|i| {
            rows.iter()
                .filter_map(|row| row.get(i))
                .map(|cell| cell.chars().count())
                .max()
                .unwrap_or(0)
        })
        .collect();
    rows.iter()
        .map(|row| {
            let mut line = String::new();
            for (i, cell) in row.iter().enumerate() {
                if i + 1 == row.len() {
                    line.push_str(cell);
                } else {
                    line.push_str(&format!("{cell:<width$}  ", width = widths[i]));
                }
            }
            line
        })
        .collect::<Vec<_>>()
        .join("\n")
}

fn tty() -> String {
    if let Ok(path) = env::var("PAGES_TTY")
        && !path.is_empty()
    {
        return path;
    }
    if cfg!(windows) {
        "CONIN$".to_string()
    } else {
        "/dev/tty".to_string()
    }
}

pub fn confirm(question: &str) -> bool {
    let Ok(file) = File::open(tty()) else {
        eprintln!("{question} [y/N] ");
        return false;
    };
    if file.is_terminal() {
        eprint!("{question} [y/N] ");
        let _ = io::stderr().flush();
    }
    let mut answer = String::new();
    if BufReader::new(file).read_line(&mut answer).is_err() {
        return false;
    }
    matches!(answer.trim(), "y" | "Y")
}

pub fn split_command(command: &str) -> Vec<String> {
    let mut words = Vec::new();
    let mut word = String::new();
    let mut quoted = false;
    let mut started = false;
    for c in command.chars() {
        match c {
            '"' => {
                quoted = !quoted;
                started = true;
            }
            c if c.is_whitespace() && !quoted => {
                if started {
                    words.push(std::mem::take(&mut word));
                    started = false;
                }
            }
            c => {
                word.push(c);
                started = true;
            }
        }
    }
    if started {
        words.push(word);
    }
    words
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        assert!(check_name("blog").is_ok());
        assert!(check_name("my-blog-2").is_ok());
        assert!(check_name(&"a".repeat(63)).is_ok());
        for bad in [
            "",
            "Blog",
            "a--b",
            "-a",
            "a-",
            "a_b",
            "a b",
            &"a".repeat(64),
        ] {
            assert!(check_name(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn people() {
        assert!(check_person("mia").is_ok());
        assert!(check_person("m2").is_ok());
        for bad in ["m", "2mia", "Mia", "eve;rm", &"a".repeat(21)] {
            assert!(check_person(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn keys() {
        assert!(valid_key(
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGs8uZ5mRWSY1oBUFdjWw2zcYyjuIAeTYHKyFj0DBfHQ olivia"
        ));
        assert!(valid_key("ssh-ed25519 AAAA=="));
        assert!(valid_key("ssh-ed25519 AAAA mia@laptop"));
        for bad in [
            "ssh-rsa AAAA eve",
            "ssh-ed25519 ",
            "ssh-ed25519 AAAA===",
            "ssh-ed25519 AAAA two words",
            "ssh-ed25519 AAAA bad;comment",
        ] {
            assert!(!valid_key(bad), "{bad}");
        }
    }

    #[test]
    fn tables() {
        let rows = vec![
            vec!["NAME".to_string(), "SIZE".to_string()],
            vec!["blog".to_string(), "12K".to_string()],
            vec!["grüsse".to_string(), "1M".to_string()],
        ];
        assert_eq!(table(&rows), "NAME    SIZE\nblog    12K\ngrüsse  1M");
    }

    #[test]
    fn commands() {
        assert_eq!(split_command("ssh"), vec!["ssh"]);
        assert_eq!(split_command("ssh -i key"), vec!["ssh", "-i", "key"]);
        assert_eq!(
            split_command(r#""C:\Program Files\Git\bin\bash.exe" "C:\a b\ssh""#),
            vec![r"C:\Program Files\Git\bin\bash.exe", r"C:\a b\ssh"]
        );
    }
}
