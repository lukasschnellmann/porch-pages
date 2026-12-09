# porch-pages

**Put a folder on the web with one command, from your own homelab.**

```sh
pages preview blog ./public   # upload to a secret preview URL
pages release blog            # look at the changes, then go live at https://blog.pages.example.com
```

`pages` is a small program that publishes static sites to a homelab over SSH. It is a single
file without dependencies besides `ssh`, and runs on Linux, macOS and Windows.

## What it does

A site is a folder with an `index.html`, or a single HTML file. `pages deploy` uploads it and
the homelab serves it at `https://<name>.<domain>`. Names are first come, first served.

- **Previews.** `pages preview` uploads to a preview at a secret, unguessable URL
  (`https://<id>.preview.<domain>`), each on its own origin. `pages release` shows what will
  change and copies the preview to the live site after you confirm. `pages rotate` gives the
  preview a new URL when the old one got around.
- **Whole-site replacement.** Every upload replaces the site in one step: visitors see either the
  old or the new version, never a mix, and files you deleted locally disappear online.
- **Guests on your porch.** People you approve get their own locked-down SSH account with a
  quota. They can only upload their own sites; there is no shell and no way to see anyone
  else's files. Access is requested through a web form and granted with `pages approve`.
- **Inside the house.** Accounts marked internal also publish internal sites with `--internal`,
  only reachable from the LAN and tailnet. These accounts only connect from there.

| Command | What it does |
| --- | --- |
| `pages deploy <name> <folder\|file.html>` | Upload a site and go live |
| `pages preview <name> <folder\|file.html>` | Upload to the secret preview |
| `pages release <name>` | Show the preview's changes, then make it live |
| `pages list` / `pages ls` | Sites with their URLs, sizes and the used quota |
| `pages rotate <name>` | New preview URL; the old one stops working |
| `pages remove <name>` | Delete a site with its preview |
| `pages --version` | Print the version |

`--internal` works with `deploy`, `preview`, `release`, `rotate` and `remove` and acts on the
internal site. Flags may stand anywhere after the command; `--` ends them.

## Installation

You need `ssh` and an account on a homelab that runs the server side
(see [Running the server](#running-the-server)). Linux and macOS ship ssh; Windows 10 and 11 have
it built in as well.

Each [release](https://github.com/lukasschnellmann/porch-pages/releases/latest) has one file per
system:

| System | File |
| --- | --- |
| Linux, x86_64 | `pages-x86_64-linux` |
| Linux, ARM | `pages-aarch64-linux` |
| macOS, Apple Silicon | `pages-aarch64-macos` |
| macOS, Intel | `pages-x86_64-macos` |
| Windows | `pages-x86_64-windows.exe` |

### Linux and macOS

```sh
mkdir -p ~/.local/bin
curl -fLo ~/.local/bin/pages https://github.com/lukasschnellmann/porch-pages/releases/latest/download/pages-x86_64-linux
chmod +x ~/.local/bin/pages
pages --version
```

Replace `pages-x86_64-linux` with the file for your system. Make sure `~/.local/bin` is in your
`PATH`. To check the download, fetch `SHA256SUMS` from the same release and compare the line for
your file with `sha256sum` (Linux) or `shasum -a 256` (macOS).

### Windows

In PowerShell:

```powershell
New-Item -ItemType Directory -Force "$env:LOCALAPPDATA\Programs\pages" | Out-Null
Invoke-WebRequest https://github.com/lukasschnellmann/porch-pages/releases/latest/download/pages-x86_64-windows.exe -OutFile "$env:LOCALAPPDATA\Programs\pages\pages.exe"
[Environment]::SetEnvironmentVariable("Path", [Environment]::GetEnvironmentVariable("Path", "User") + ";$env:LOCALAPPDATA\Programs\pages", "User")
```

Open a new terminal, then `pages --version` works in PowerShell, cmd and Git Bash. `ssh` is the
OpenSSH client that comes with Windows; the configuration lives in `%USERPROFILE%\.ssh\config`.

### From source

```sh
cargo install --git https://github.com/lukasschnellmann/porch-pages
```

### Nix

```sh
nix profile add github:lukasschnellmann/porch-pages
```

or, in a NixOS or Home Manager configuration:

```nix
{
  inputs.porch-pages.url = "github:lukasschnellmann/porch-pages";
  # ...
  environment.systemPackages = [inputs.porch-pages.packages.${pkgs.stdenv.hostPlatform.system}.pages];
}
```

The package includes completions for fish.

### Getting access

1. Create a key: `ssh-keygen -t ed25519 -f ~/.ssh/pages -C pages`
2. Request access with the form on `https://<domain>`, pasting the line from `~/.ssh/pages.pub`.
3. Once approved, add the host to `~/.ssh/config`:

   ```
   Host <domain>
     Port 2222
     User pages-<you>
     IdentityFile ~/.ssh/pages
     IdentitiesOnly yes
   ```

4. Tell `pages` which entry to use, in `~/.profile` or your shell's startup file:

   ```sh
   export PAGES_HOST=<domain>
   ```

   On Windows: `[Environment]::SetEnvironmentVariable("PAGES_HOST", "<domain>", "User")`.
5. Run `ssh <domain>` once and compare the fingerprint ssh shows with the one on the form page.
   `pages` never asks about unknown hosts and fails until the key is accepted.

`PAGES_SSH_COMMAND` replaces `ssh`, for example `ssh -i ~/.ssh/other`; a path with
spaces goes in double quotes.

## Under the hood

### Overview

```mermaid
flowchart LR
  subgraph you[Your computer]
    cli["pages (Rust)"]
  end
  subgraph homelab[Homelab]
    sshd["sshd :2222"] --> server["pages-server<br/>(forced command)"]
    server --> files["pages-files<br/>(unpack, compare)"]
    server --> disk[("/srv/pages<br/>/srv/sites<br/>/srv/previews")]
    caddy[Caddy] --> disk
  end
  cli -- "ssh: prepare, upload, release, …" --> sshd
  visitor((Visitor)) -- "https://name.domain" --> caddy
```

The client never gets a shell. Every key of a pages account runs `pages-server` as SSH forced
command; the command the client asked for arrives in `SSH_ORIGINAL_COMMAND`, and the server only
knows the commands below. All logic that decides what a person may do lives on the server; the
client's own checks only give earlier and friendlier errors.

### Protocol

Each call is one `ssh <host> <command> <args…>`. All calls of one `pages` run share a single SSH
connection (`ControlMaster` with a socket in `/tmp/pages.*`, removed at the end), so the key is
used once per run; on Windows, whose OpenSSH has no `ControlMaster`, it connects per call. Names match `^[a-z0-9]+(-[a-z0-9]+)*$` with at
most 63 characters, since they become subdomains.

| Command | Does | Prints |
| --- | --- | --- |
| `prepare <scope> <name> <preview\|live>` | Claims the name if free, creates the folder | Largest file in MiB |
| `upload <scope> <name> <preview\|live>` | Reads a tar archive from stdin and swaps it in | Changes, one per line |
| `preview <scope> <name> <rotate 0\|1>` | Creates, keeps or replaces the preview id | Preview URL |
| `diff <scope> <name>` | Compares preview and live | Changes, one per line |
| `release <scope> <name>` | Copies the preview to live | Live URL |
| `url <scope> <name>` | Checks the site exists | Live URL |
| `list` | Own sites, tab-separated | `scope, name, changed, size, live URL, preview URL`; last line `quota, used, limit` |
| `remove <scope> <name>` | Deletes the site, its name, preview and Anubis marker | Nothing |

The scope is `public` or `internal`; the forced command decides which scopes an account may use.
Changes are listed as `+ path` (new), `* path` (changed) and `- path` (deleted). Errors go to
stderr with exit code 1. A client that does not understand an answer asks the user to download
the current version.

### Deploying

1. The client checks the source: a folder needs an `index.html` and must not contain symlinks;
   a single `.html` file is sent as `index.html`.
2. `prepare` claims the name and returns the largest file size allowed; the client refuses
   bigger files before uploading anything.
3. The client packs all files except hidden ones (`.git`, `.env`, …) into a tar stream, sorted by
   path, and pipes it into `upload`. It writes the archive itself (ustar, with pax headers for
   paths over 100 characters), so no `tar` is needed on the computer.
4. `pages-files extract` unpacks the stream next to the site into `.<target>.new`. It accepts only
   regular files and folders, skips hidden entries, refuses `..`, links and devices, keeps
   absolute paths inside the folder, enforces the size limit and sets modes to 755 and 644. A
   refused upload leaves the site untouched and the rest of the stream is read, so the client
   only sees the server's message.
5. Without `index.html` the upload is refused. Otherwise the changes are printed and the new
   folder replaces the old one with `mv --exchange` (one atomic `renameat2`), falling back to two
   renames where the file system cannot exchange.

While the new folder is unpacked, old and new version both count towards the quota, so a single
site can use at most about half of it.

### Layout on the homelab

```
/srv/pages/people/<person>/<site>/live/      the site; folder pages-<person>:caddy 0750
/srv/pages/people/<person>/<site>/staging/   its preview
/srv/pages/names/<site> -> ../people/<person>/<site>     who owns a name; Caddy serves names/<site>/live
/srv/pages/protected/<site>                  marker: visitors solve an Anubis challenge
/srv/sites/<site>/{live,staging}/            internal sites; group pages-internal, setgid
/srv/previews/public/<id> -> /srv/pages/people/<person>/<site>/staging    https://<id>.preview.<domain>/
/srv/previews/internal/<id> -> /srv/sites/<site>/staging                  https://<id>.preview.<internal domain>/
```

A name belongs to whoever created its link in `names/` first. `names/`, `protected/` and the
preview folder have the sticky bit, so people can only remove their own links.

### Isolation

- **SSH**: keys carry `restrict` and the forced command: no shell, no forwarding, no TTY. The
  public port 2222 only admits members of the group `pages`; port 22 stays internal.
- **Files**: each person's folder belongs to them with group `caddy` and mode 0750, so people
  cannot read each other's files and only Caddy can serve them.
- **Space**: a ZFS user quota per person (default 100 MiB, previews included) and a largest file
  per upload (default 20 MiB), both configurable per person.
- **Previews**: ids are 128 random bits in base32, served with `noindex` and
  `Referrer-Policy: no-referrer`, each on its own subdomain. Internal previews are only reachable
  from the LAN and tailnet, like internal sites.
- **Internal accounts**: they are in the group `pages-internal`, which sshd denies on the public
  port, and their key only works from the LAN and tailnet (`from=`).
- **Anubis**: people can choose that visitors of their sites solve a short browser challenge,
  which keeps AI scrapers out (and search engines too). Visitors from the LAN and tailnet are
  never challenged.

### Access requests

```mermaid
sequenceDiagram
  participant P as Person
  participant F as Form (pages-request)
  participant A as Admin (pages)
  participant S as Homelab (pages-admin, pages-setup)
  participant W as pages-welcome
  P->>F: name, e-mail, ed25519 key, Anubis choice
  F->>F: validate, store /var/lib/pages-requests/<name>.json
  A->>F: pages requests (over SSH)
  A->>S: pages approve <name>: pages-admin adds the person to users.json
  S->>S: pages-setup creates the account, folder and quota; sshd reads the key from users.json
  W->>P: welcome mail with the setup steps, then delete the address
```

`pages reject <name>` deletes a request, `pages revoke <name>` takes access away again and deletes
the account with its sites and previews. Nothing needs a deploy. The form accepts at most 20 open requests.

The form, the welcome mail and the page with the setup steps come from
[server/pages-web.py](server/pages-web.py). The flake builds them with `mkPagesWeb` (the form
and the mail) and `mkPagesSite` (the page), and the folders and quotas with `mkPagesSetup`.
`keyPattern` is the key format the form, `pages-admin` and `pages-keys` accept.

The page is built once per language: the default language at `/` and every language at
`/<lang>/`. The form sends its language along, so the answer and the welcome mail use it too.
The welcome mail comes from `fromName` in its settings, `porch-pages` if it is not set.

#### Adding a language

All texts are in [server/locales](server/locales), one JSON file per language with the same keys
as `en.json`. To add one, copy `en.json` to `<lang>.json`, translate the values and keep the
`{placeholders}`. Texts that are missing fall back to the default language, then to English.
`bats tests/web.bats` checks that every file has all keys.

### Internal sites

Accounts whose forced command passes `true` as fifth argument may use the scope `internal`:
sites in `/srv/sites/<name>/{live,staging}`, served at `https://<name>.<internal domain>` to the
LAN and tailnet only. Names of homelab services, listed in `/etc/homelab/reserved-sites`, are
refused, and `preview` is reserved in both scopes. Uploads use the same tar stream and atomic
swap; files are group-writable, so everyone in `pages-internal` can change every internal site.

The admin commands use a full SSH login on the homelab:

| Variable | Meaning |
| --- | --- |
| `PAGES_HOST` | SSH destination of the own pages account; required |
| `PAGES_ADMIN_HOST` | Full login on the homelab; enables `requests`, `approve`, `reject`, `rekey`, `revoke` |

The admin commands run `pages-admin` on the homelab, which changes `/var/lib/pages/users.json`
under a lock. `pages rekey <person> <key|file.pub>` replaces a person's key; it works right away.

The users file is a JSON object with one entry per person. `quota`, `maxFile`, `anubis` and
`internal` are optional; other fields stay as they are:

```json
{
  "mia": {
    "key": "ssh-ed25519 AAAA… mia@laptop",
    "anubis": true
  }
}
```

### Running the server

The flake exports `lib.mkPagesServer`, which builds the forced command with its paths:

```nix
server = inputs.porch-pages.lib.mkPagesServer pkgs {
  people = "/srv/pages/people";
  names = "/srv/pages/names";
  protected = "/srv/pages/protected";
  previews = "/srv/previews/public";
  domain = "pages.example.com";
  sites = "/srv/sites";
  internalPreviews = "/srv/previews/internal";
  internalDomain = "home.example.com";
  reserved = "/etc/homelab/reserved-sites";
};
```

The accounts come from `/var/lib/pages/users.json` at runtime, not from the configuration:

- `mkPagesKeys` builds `pages-keys`, the `AuthorizedKeysCommand` for the group `pages`. It prints
  `restrict,command="pages-server <person> <quota> <maxFile> <anubis> <internal>" <key>` for the
  account sshd asks about, so a changed key works on the next connection.
- `mkPagesSetup` builds `pages-setup`, which runs as root whenever `users.json` changes (a
  systemd path unit): it creates and removes the `pages-<person>` accounts (`users.mutableUsers`
  must be on), folders and ZFS quotas, and writes the names for the form and the welcome mail.
- `mkPagesAdmin` builds `pages-admin` for the admin's login on the homelab.

Caddy and Anubis are part of a NixOS module that is not in this repository.

### Development

```sh
nix develop          # cargo, bats, shellcheck, shfmt, alejandra, python
cargo build          # the client in target/debug/pages
cargo test           # unit tests of the client
bats tests           # all other tests, against target/debug/pages
nix flake check      # formatting, lint, all tests against the package, server build
nix fmt              # format Rust, shell and Nix files
```

The tests need no homelab. `tests/client.bats` replaces ssh with a stub that records calls;
`tests/server.bats` runs the server against a temporary folder; `tests/e2e.bats` and
`tests/admin.bats` connect the real client to the real server through a fake `ssh` that does
what sshd and the forced command do. `PAGES_CLIENT` points the tests at another client.
CI runs everything on Linux and builds and tests the client on macOS and Windows.

To release, set `version` in `Cargo.toml`, commit, and push a tag `v<version>`. The release
workflow checks that both match, runs the tests, builds the client for every system in the
table above and publishes the files with `SHA256SUMS`.

## License

[MIT](LICENSE)
