use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use crate::util::{Res, die};

pub enum Source {
    Dir(PathBuf),
    File(PathBuf),
}

pub struct Entry {
    pub name: String,
    pub path: PathBuf,
    pub size: u64,
}

impl Source {
    pub fn open(arg: &str) -> Res<Source> {
        let path = PathBuf::from(arg);
        if path.is_file() {
            if !(arg.ends_with(".html") || arg.ends_with(".htm")) {
                return Err(die("A single file must be an .html file."));
            }
            Ok(Source::File(path))
        } else if path.is_dir() {
            if !path.join("index.html").is_file() {
                return Err(die(format!("{arg} has no index.html.")));
            }
            let mut files = Vec::new();
            let mut links = Vec::new();
            walk(&path, "", &mut files, &mut links)
                .map_err(|error| die(format!("Cannot read {arg}: {error}")))?;
            if !links.is_empty() {
                links.sort();
                let shown: Vec<String> = links.iter().map(|rel| shown_path(&path, rel)).collect();
                return Err(die(format!(
                    "Symlinks are not allowed:\n{}",
                    shown.join("\n")
                )));
            }
            Ok(Source::Dir(path))
        } else {
            Err(die(format!("{arg} is neither a folder nor a file.")))
        }
    }

    pub fn files(&self) -> Res<Vec<Entry>> {
        match self {
            Source::File(path) => {
                let size = fs::metadata(path)
                    .map_err(|error| die(format!("Cannot read {}: {error}", path.display())))?
                    .len();
                Ok(vec![Entry {
                    name: "./index.html".to_string(),
                    path: path.clone(),
                    size,
                }])
            }
            Source::Dir(dir) => {
                let mut files = Vec::new();
                let mut links = Vec::new();
                walk(dir, "", &mut files, &mut links)
                    .map_err(|error| die(format!("Cannot read {}: {error}", dir.display())))?;
                files.sort();
                files
                    .into_iter()
                    .map(|rel| {
                        let path = dir.join(&rel);
                        let size = fs::metadata(&path)
                            .map_err(|error| {
                                die(format!("Cannot read {}: {error}", path.display()))
                            })?
                            .len();
                        Ok(Entry {
                            name: format!("./{rel}"),
                            path,
                            size,
                        })
                    })
                    .collect()
            }
        }
    }
}

fn shown_path(dir: &Path, rel: &str) -> String {
    let base = dir.to_string_lossy();
    let base = base.trim_end_matches(['/', '\\']);
    format!("{base}/{rel}")
}

fn walk(
    dir: &Path,
    prefix: &str,
    files: &mut Vec<String>,
    links: &mut Vec<String>,
) -> io::Result<()> {
    for entry in fs::read_dir(dir)? {
        let entry = entry?;
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') {
            continue;
        }
        let rel = format!("{prefix}{name}");
        let kind = entry.file_type()?;
        if kind.is_symlink() {
            links.push(rel);
        } else if kind.is_dir() {
            walk(&entry.path(), &format!("{rel}/"), files, links)?;
        } else if kind.is_file() {
            files.push(rel);
        }
    }
    Ok(())
}

pub fn larger_than(source: &Source, files: &[Entry], limit: u64) -> Vec<String> {
    files
        .iter()
        .filter(|entry| entry.size > limit)
        .map(|entry| match source {
            Source::File(path) => path.display().to_string(),
            Source::Dir(dir) => shown_path(dir, entry.name.trim_start_matches("./")),
        })
        .collect()
}

fn octal(field: &mut [u8], value: u64) {
    let digits = field.len() - 1;
    let text = format!("{value:0digits$o}");
    field[..digits].copy_from_slice(&text.as_bytes()[text.len() - digits..]);
    field[digits] = 0;
}

fn header(name: &[u8], prefix: &[u8], size: u64, mode: u64, mtime: u64, kind: u8) -> [u8; 512] {
    let mut block = [0u8; 512];
    block[..name.len()].copy_from_slice(name);
    octal(&mut block[100..108], mode);
    octal(&mut block[108..116], 0);
    octal(&mut block[116..124], 0);
    octal(&mut block[124..136], size);
    octal(&mut block[136..148], mtime);
    block[148..156].copy_from_slice(b"        ");
    block[156] = kind;
    block[257..263].copy_from_slice(b"ustar\0");
    block[263..265].copy_from_slice(b"00");
    block[345..345 + prefix.len()].copy_from_slice(prefix);
    let sum: u64 = block.iter().map(|&b| u64::from(b)).sum();
    let text = format!("{sum:06o}\0 ");
    block[148..156].copy_from_slice(text.as_bytes());
    block
}

fn split_name(name: &[u8]) -> Option<(&[u8], &[u8])> {
    if name.len() <= 100 {
        return Some((name, &[]));
    }
    (0..name.len())
        .filter(|&i| name[i] == b'/')
        .find(|&i| i <= 155 && name.len() - i - 1 <= 100 && name.len() - i - 1 > 0)
        .map(|i| (&name[i + 1..], &name[..i]))
}

fn pax_record(key: &str, value: &str) -> Vec<u8> {
    let body = format!(" {key}={value}\n");
    let mut length = body.len() + 1;
    while format!("{length}{body}").len() != length {
        length += 1;
    }
    format!("{length}{body}").into_bytes()
}

fn pad(out: &mut impl Write, written: u64) -> io::Result<()> {
    let rest = (512 - written % 512) % 512;
    out.write_all(&vec![0u8; rest as usize])
}

#[cfg(unix)]
fn mode_of(meta: &fs::Metadata) -> u64 {
    use std::os::unix::fs::PermissionsExt;
    u64::from(meta.permissions().mode() & 0o777)
}

#[cfg(not(unix))]
fn mode_of(_: &fs::Metadata) -> u64 {
    0o644
}

pub fn write_tar(files: &[Entry], out: &mut impl Write) -> io::Result<()> {
    for entry in files {
        let file = File::open(&entry.path)?;
        let meta = file.metadata()?;
        let mtime = meta
            .modified()
            .ok()
            .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
            .map_or(0, |d| d.as_secs());
        let mode = mode_of(&meta);
        let name = entry.name.as_bytes();
        let (short, prefix) = match split_name(name) {
            Some(parts) => parts,
            None => {
                let record = pax_record("path", &entry.name);
                out.write_all(&header(
                    b"./@PaxHeader",
                    &[],
                    record.len() as u64,
                    0o644,
                    mtime,
                    b'x',
                ))?;
                out.write_all(&record)?;
                pad(out, record.len() as u64)?;
                (&name[..100], &[][..])
            }
        };
        out.write_all(&header(short, prefix, entry.size, mode, mtime, b'0'))?;
        let copied = io::copy(&mut file.take(entry.size), out)?;
        if copied < entry.size {
            out.write_all(&vec![0u8; (entry.size - copied) as usize])?;
        }
        pad(out, entry.size)?;
    }
    out.write_all(&[0u8; 1024])?;
    out.flush()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn short_names_fit_the_header() {
        assert_eq!(
            split_name(b"./index.html"),
            Some((&b"./index.html"[..], &b""[..]))
        );
    }

    #[test]
    fn long_names_use_the_prefix() {
        let name = format!("./{}/{}", "a".repeat(80), "b".repeat(60));
        let (short, prefix) = split_name(name.as_bytes()).unwrap();
        assert_eq!(short, "b".repeat(60).as_bytes());
        assert_eq!(prefix, format!("./{}", "a".repeat(80)).as_bytes());
    }

    #[test]
    fn names_without_a_split_need_pax() {
        let name = format!("./{}", "a".repeat(120));
        assert!(split_name(name.as_bytes()).is_none());
    }

    #[test]
    fn pax_records_count_their_own_length() {
        let record = pax_record("path", "./x");
        let text = String::from_utf8(record.clone()).unwrap();
        let (length, _) = text.split_once(' ').unwrap();
        assert_eq!(length.parse::<usize>().unwrap(), record.len());
        let record = pax_record("path", &"a".repeat(95));
        assert_eq!(record.len(), 105);
        assert!(String::from_utf8(record).unwrap().starts_with("105 "));
    }

    #[test]
    fn headers_have_a_valid_checksum() {
        let block = header(b"./index.html", b"", 5, 0o644, 0, b'0');
        let stored =
            u64::from_str_radix(std::str::from_utf8(&block[148..154]).unwrap(), 8).unwrap();
        let mut copy = block;
        copy[148..156].copy_from_slice(b"        ");
        assert_eq!(stored, copy.iter().map(|&b| u64::from(b)).sum::<u64>());
    }
}
