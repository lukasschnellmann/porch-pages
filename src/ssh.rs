use std::env;
use std::fs;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::path::PathBuf;
use std::process::{ChildStdin, Command, Stdio};
use std::thread;

use crate::util::{Fail, Res, split_command};

pub enum Out {
    Capture,
    Indent,
    Inherit,
}

pub type Input<'a> = &'a (dyn Fn(&mut ChildStdin) -> io::Result<()> + Sync);

pub struct Ssh {
    program: Vec<String>,
    mux: Option<PathBuf>,
}

impl Ssh {
    pub fn new() -> Ssh {
        let program = env::var("PAGES_SSH_COMMAND")
            .ok()
            .map(|command| split_command(&command))
            .filter(|words| !words.is_empty())
            .unwrap_or_else(|| vec!["ssh".to_string()]);
        Ssh {
            program,
            mux: multiplex_dir(),
        }
    }

    fn command(&self) -> Command {
        let mut command = Command::new(&self.program[0]);
        command.args(&self.program[1..]);
        command
    }

    pub fn run(&self, target: &str, args: &[&str], input: Option<Input>, out: Out) -> Res<String> {
        let mut command = self.command();
        command.args(["-o", "BatchMode=yes"]);
        if let Some(mux) = &self.mux {
            command.args([
                "-o".to_string(),
                "ControlMaster=auto".to_string(),
                "-o".to_string(),
                format!("ControlPath={}/%C", mux.display()),
                "-o".to_string(),
                "ControlPersist=10".to_string(),
            ]);
        }
        command.arg(target).args(args);
        command.stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        });
        command.stdout(match out {
            Out::Inherit => Stdio::inherit(),
            Out::Capture | Out::Indent => Stdio::piped(),
        });

        let mut child = command.spawn().map_err(|error| {
            eprintln!("Cannot run {}: {error}", self.program[0]);
            Fail(127)
        })?;
        let stdin = child.stdin.take();
        let stdout = child.stdout.take();

        let captured = thread::scope(|scope| {
            let writer = stdin.map(|mut stdin| {
                scope.spawn(move || {
                    if let Some(input) = input {
                        let _ = input(&mut stdin);
                    }
                })
            });
            let mut captured = String::new();
            if let Some(stdout) = stdout {
                match out {
                    Out::Indent => {
                        for line in BufReader::new(stdout).lines().map_while(Result::ok) {
                            let mut console = io::stdout().lock();
                            let _ = writeln!(console, "  {line}");
                            let _ = console.flush();
                        }
                    }
                    _ => {
                        let mut bytes = Vec::new();
                        let _ = BufReader::new(stdout).read_to_end(&mut bytes);
                        captured = String::from_utf8_lossy(&bytes).into_owned();
                    }
                }
            }
            if let Some(writer) = writer {
                let _ = writer.join();
            }
            captured
        });

        let status = child.wait().map_err(|_| Fail(1))?;
        if status.success() {
            Ok(captured.trim_end_matches(['\n', '\r']).to_string())
        } else if status.code() == Some(255) {
            eprintln!(
                "Could not connect to {target}. On the first connection, run `ssh {target}` once to check and accept its fingerprint. Otherwise check the Host entry in ~/.ssh/config and that your access was approved."
            );
            Err(Fail(255))
        } else {
            Err(Fail(status.code().filter(|code| *code != 0).unwrap_or(1)))
        }
    }

    pub fn cleanup(&self) {
        let Some(mux) = &self.mux else {
            return;
        };
        for socket in sockets(mux) {
            let _ = self
                .command()
                .args([
                    "-o".to_string(),
                    format!("ControlPath={}", socket.display()),
                ])
                .args(["-O", "exit", "pages"])
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status();
        }
        let _ = fs::remove_dir_all(mux);
    }
}

#[cfg(unix)]
fn multiplex_dir() -> Option<PathBuf> {
    use std::os::unix::fs::DirBuilderExt;
    for _ in 0..10 {
        let dir = crate::temp_name("/tmp/pages.");
        if fs::DirBuilder::new().mode(0o700).create(&dir).is_ok() {
            return Some(dir);
        }
    }
    None
}

#[cfg(not(unix))]
fn multiplex_dir() -> Option<PathBuf> {
    None
}

#[cfg(unix)]
fn sockets(dir: &PathBuf) -> Vec<PathBuf> {
    use std::os::unix::fs::FileTypeExt;
    fs::read_dir(dir)
        .map(|entries| {
            entries
                .filter_map(Result::ok)
                .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_socket()))
                .map(|entry| entry.path())
                .collect()
        })
        .unwrap_or_default()
}

#[cfg(not(unix))]
fn sockets(_: &PathBuf) -> Vec<PathBuf> {
    Vec::new()
}
