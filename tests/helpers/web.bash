# shellcheck shell=bash disable=SC2034

bats_load_library bats-support
bats_load_library bats-assert

WEB=$BATS_TEST_DIRNAME/../server/pages-web.py
LOCALES=$BATS_TEST_DIRNAME/../server/locales
KEY_REGEX=$(<"$BATS_TEST_DIRNAME/../server/key.regex")
PAGES=${PAGES_CLIENT:-$BATS_TEST_DIRNAME/../target/debug/pages}
KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGs8uZ5mRWSY1oBUFdjWw2zcYyjuIAeTYHKyFj0DBfHQ mia@laptop"

start_form() {
  requests=$BATS_TEST_TMPDIR/requests
  taken=$BATS_TEST_TMPDIR/taken
  mkdir -p "$requests"
  : >"$taken"
  port=$((20000 + RANDOM % 20000))
  python3 -I "$WEB" request "$port" "$requests" "$taken" "${1:-20}" de 3>&- 2>/dev/null &
  form_pid=$!
  for _ in $(seq 50); do
    curl -s -o /dev/null "http://127.0.0.1:$port/" && return
    sleep 0.1
  done
  fail "form did not start"
}

stop_form() {
  [[ -z ${form_pid:-} ]] || kill "$form_pid" 2>/dev/null || true
}

post() {
  curl -s -w '\n%{http_code}' "http://127.0.0.1:$port/request" "$@"
}

settings() {
  cat >"$BATS_TEST_TMPDIR/settings.json" <<JSON
{"domain": "pages.example.com", "port": 2222, "fingerprint": "SHA256:test", "quota": {}, "defaultQuota": 100,
 "maxFile": 20, "version": "9.9.9", "language": "de", "from": "no-reply@example.com",
 "replyTo": "admin@example.com"}
JSON
  echo "$BATS_TEST_TMPDIR/settings.json"
}

render_mail() {
  python3 -I - "$WEB" "$(settings)" "$@" <<'PY'
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("web", sys.argv[1])
web = importlib.util.module_from_spec(spec)
spec.loader.exec_module(web)
settings = json.load(open(sys.argv[2]))
web.DEFAULT = "de"
if len(sys.argv) > 4:
    settings["fromName"] = sys.argv[4]
msg = web.mail(settings, {"name": "mia", "email": "mia@example.com", "lang": sys.argv[3], "anubis": True})
print(msg["Subject"])
print(msg["From"])
print(msg.get_content())
PY
}

teardown() {
  stop_form
}
