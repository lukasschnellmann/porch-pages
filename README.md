# porch-pages

**Put a folder on the web with one command, from your own homelab.**

```sh
pages deploy --staging blog ./public   # upload to a secret preview URL
pages release blog                     # look at the changes, then go live at https://blog.pages.example.com
```

`pages` is a small program that publishes static sites to a homelab over SSH. It is a single
file without dependencies besides `ssh`, and runs on Linux, macOS and Windows.

## What it does

A site is a folder with an `index.html`, or a single HTML file. `pages deploy` uploads it and
the homelab serves it at `https://<name>.<domain>`. Names are first come, first served.

- **Previews.** `--staging` uploads to a preview at a secret, unguessable URL. `pages release`
  shows what will change and copies the preview to the live site after you confirm.
  `pages rotate` gives the preview a new URL when the old one got around.
- **Whole-site replacement.** Every upload replaces the site in one step: visitors see either the
  old or the new version, never a mix, and files you deleted locally disappear online.
- **Guests on your porch.** People you approve get their own locked-down SSH account with a
  quota. They can only upload their own sites; there is no shell and no way to see anyone
  else's files. Access is requested through a web form and granted with `pages approve`.
- **Inside the house.** On the admin's machine the same command publishes internal sites, only
  reachable from the LAN and tailnet, and `--public` switches to the public ones.

| Command | What it does |
| --- | --- |
| `pages deploy [--staging] [--named] <name> <folder\|file.html>` | Upload a site, live or as preview |
| `pages release <name>` | Show the preview's changes, then make it live |
| `pages list` / `pages ls` | Sites with their URLs, sizes and the used quota |
| `pages rotate [--named] <name>` | New preview URL; the old one stops working |
| `pages remove <name>` | Delete a site with its preview |
| `pages --version` | Print the version |

Flags may stand anywhere after the command; `--` ends them. `--named` uses the site name as
preview id instead of a random one, which makes the preview guessable. Previews live under a path, so sites must use relative links (`style.css`, not
`/style.css`).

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
3. Once approved, add the host to `~/.ssh/config` and compare the fingerprint ssh shows on the
   first connection with the one on the form page:

   ```
   Host <domain>
     Port 2222
     User pages-<you>
     IdentityFile ~/.ssh/pages
     IdentitiesOnly yes
   ```

`PAGES_HOST` overrides the SSH destination, `PAGES_DOMAIN` and `PAGES_STATIC_DOMAIN` the domains
`pages` prints. `PAGES_SSH_COMMAND` replaces `ssh`, for example `ssh -i ~/.ssh/other`; a path with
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
    server --> disk[("/srv/pages<br/>/srv/static")]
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
| `prepare <name> <staging\|live>` | Claims the name if free, creates the folder | `<largest file in MiB> <live URL>` |
| `upload <name> <staging\|live>` | Reads a tar archive from stdin and swaps it in | Changes, one per line |
| `preview <name> <named 0\|1> <rotate 0\|1>` | Creates, keeps or replaces the preview id | Preview URL |
| `diff <name>` | Compares preview and live | Changes, one per line |
| `release <name>` | Copies the preview to live | Live URL |
| `list` | Own sites, tab-separated | `name, changed, size, live URL, preview URL`; last line `quota, used, limit` |
| `remove <name>` | Deletes the site, its name, preview and Anubis marker | Nothing |
| `rsync --server …` | Uploads of clients before 1.0, through `rrsync` | rsync protocol |

Changes are listed as `+ path` (new), `* path` (changed) and `- path` (deleted). Errors go to
stderr with exit code 1. The server stays compatible with older clients: answers only gain fields
at the end and commands are not renamed. A client that does not understand an answer asks the
user to download the current version. `rsync` uploads are logged, so the command can be dropped
once no one uses it.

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
/srv/static/<id> -> ../pages/people/<person>/<site>/staging   previews at https://<static domain>/<id>/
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
  `Referrer-Policy: no-referrer`. All previews share one origin, so they are for looking, not for
  secrets.
- **Anubis**: people can choose that visitors of their sites solve a short browser challenge,
  which keeps AI scrapers out (and search engines too). Visitors from the LAN and tailnet are
  never challenged.

### Access requests

```mermaid
sequenceDiagram
  participant P as Person
  participant F as Form (pages-request)
  participant A as Admin (pages)
  participant N as NixOS config
  participant W as pages-welcome
  P->>F: name, e-mail, ed25519 key, Anubis choice
  F->>F: validate, store /var/lib/pages-requests/<name>.json
  A->>F: pages requests (over SSH)
  A->>N: pages approve <name> adds the person to pages-users.nix
  A->>N: commit and deploy: account, key, quota
  W->>P: welcome mail with the setup steps, then delete the address
```

`pages reject <name>` deletes a request. The form accepts at most 20 open requests.

### Admin mode

When `PAGES_ADMIN_HOST` (a full SSH login on the homelab) and `PAGES_INTERNAL_DOMAIN` are set,
sites are internal by default and `--public` selects the public ones. Internal sites are written
over the admin login to `/srv/sites/<name>/{live,staging}` and served at
`https://<name>.<internal domain>` to the LAN and tailnet only; their previews share
`/srv/static`. Names of homelab services, listed in `/etc/homelab/reserved-sites`, are refused.
Uploads use the same tar stream and atomic swap; comparing and swapping run as a small shell
script on the homelab.

| Variable | Meaning |
| --- | --- |
| `PAGES_HOST` | SSH destination of the own pages account |
| `PAGES_ADMIN_HOST` | Full login on the homelab; enables admin mode |
| `PAGES_INTERNAL_DOMAIN` | Internal sites are at `<name>.<this>` |
| `PAGES_DOMAIN`, `PAGES_STATIC_DOMAIN` | Domains of public sites and previews |
| `PAGES_USERS_FILE` | File `pages approve` adds people to |
| `PAGES_REQUESTS` | Folder with the access requests on the homelab |

### Running the server

The flake exports `lib.mkPagesServer`, which builds the forced command with its paths:

```nix
server = inputs.porch-pages.lib.mkPagesServer pkgs {
  people = "/srv/pages/people";
  names = "/srv/pages/names";
  protected = "/srv/pages/protected";
  previews = "/srv/static";
  domain = "pages.example.com";
  staticDomain = "static.example.com";
};
# per person:
users.users."pages-${person}".openssh.authorizedKeys.keys = [
  ''restrict,command="${server}/bin/pages-server ${person} ${quota} ${maxFile} ${anubis}" ${key}''
];
```

Accounts, quotas, Caddy, Anubis, the request form and the welcome mail are part of a NixOS module
that is not in this repository.

### Development

```sh
nix develop          # cargo, bats, shellcheck, shfmt, alejandra, rsync, python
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
CI runs everything on Linux and builds and tests the client on macOS and Windows. A separate job runs the end-to-end tests tagged
`compat` with the latest released client, so changes to the server cannot break clients people
already downloaded.

To release, set `version` in `Cargo.toml`, commit, and push a tag `v<version>`. The release
workflow checks that both match, runs the tests, builds the client for every system in the
table above and publishes the files with `SHA256SUMS`.

## License

[MIT](LICENSE)
