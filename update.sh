#!/usr/bin/env bash
# Updates Movie Streamer to the latest version on GitHub. Run as root inside the container:
#
#   movie-streamer-update          (once this script has been run or installed)
#   bash <(curl -fsSL https://raw.githubusercontent.com/version-au/movie-streamer/main/update.sh)
#
# Your settings (/etc/movie-streamer.env), stream key and queue are kept.
# Options:  -y  update without asking, even if a movie is streaming
#           -f  reinstall even if already up to date
set -euo pipefail
REPO="${REPO:-version-au/movie-streamer}"
BRANCH="${BRANCH:-main}"
APP=/opt/movie-streamer
ENV_FILE=/etc/movie-streamer.env
YES=0 FORCE=0
for a in "$@"; do
  case "$a" in
    -y) YES=1 ;; -f) FORCE=1 ;;
    *) echo "Unknown option: $a (use -y and/or -f)" >&2; exit 1 ;;
  esac
done

[ "$(id -u)" -eq 0 ] || { echo "Run this as root (inside the container)." >&2; exit 1; }
[ -f "$APP/app.py" ] || { echo "Movie Streamer isn't installed in $APP. Use install.sh first." >&2; exit 1; }

echo "== Downloading the latest version"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL "https://github.com/$REPO/archive/refs/heads/$BRANCH.tar.gz" | tar -xz -C "$tmp" --strip-components=1
[ -f "$tmp/app.py" ] || { echo "The download didn't contain the app." >&2; exit 1; }

same() { cmp -s "$1" "$2"; }
# Replace this script by renaming (new file), never by writing over it: bash reads a
# running script as it goes, so changing it in place would break this run.
put_self() {
  install -m 755 "$tmp/update.sh" "$APP/.update.sh.new" && mv -f "$APP/.update.sh.new" "$APP/update.sh"
  ln -sf "$APP/update.sh" /usr/local/bin/movie-streamer-update
}
changed=0
same "$tmp/app.py" "$APP/app.py" || changed=1
diff -rq "$tmp/static" "$APP/static" >/dev/null 2>&1 || changed=1
same "$tmp/requirements.txt" "$APP/requirements.txt" || changed=1
same "$tmp/movie-streamer.service" /etc/systemd/system/movie-streamer.service || changed=1
if [ "$changed" -eq 0 ] && [ "$FORCE" -eq 0 ]; then
  put_self
  echo "Already up to date."
  exit 0
fi

# Restarting stops a stream that's running: check first.
setting() { sed -n "s/^$1=//p" "$ENV_FILE" 2>/dev/null | tail -1 | sed 's/^"\(.*\)"$/\1/'; }
port=$(setting PORT); port=${port:-8080}
user=$(setting APP_USER); pass=$(setting APP_PASSWORD)
auth=(); [ -n "$pass" ] && auth=(-u "${user:-admin}:$pass")
status=$(curl -fs --max-time 5 "${auth[@]}" "http://127.0.0.1:$port/api/status" 2>/dev/null || true)
if [ "$YES" -eq 0 ] && echo "$status" | grep -Eq '"state": ?"(playing|paused|preparing)"'; then
  if [ -t 0 ]; then
    read -r -p "A movie is streaming and the update will stop it. Update now? [y/N] " ans
    [[ "$ans" =~ ^[Yy] ]] || { echo "Cancelled. Nothing was changed."; exit 0; }
  else
    echo "A movie is streaming. Run again when it's finished, or add -y to update anyway." >&2
    exit 1
  fi
fi

echo "== Installing"
reqs_changed=0
same "$tmp/requirements.txt" "$APP/requirements.txt" || reqs_changed=1
cp "$tmp/app.py" "$tmp/requirements.txt" "$APP/"
put_self
rm -rf "$APP/static"
cp -r "$tmp/static" "$APP/static"
if [ -d "$tmp/tests" ]; then
  rm -rf "$APP/tests"
  cp -r "$tmp/tests" "$APP/tests"
fi
if [ "$reqs_changed" -eq 1 ] || [ "$FORCE" -eq 1 ]; then
  "$APP/venv/bin/pip" install -q -r "$APP/requirements.txt"
fi
chown -R streamer:streamer "$APP"
if ! same "$tmp/movie-streamer.service" /etc/systemd/system/movie-streamer.service; then
  cp "$tmp/movie-streamer.service" /etc/systemd/system/
  systemctl daemon-reload
fi

echo "== Restarting"
systemctl restart movie-streamer
sleep 2
if systemctl is-active --quiet movie-streamer; then
  echo "Updated. Reload the page in your browser (Ctrl+F5)."
else
  echo "The service didn't start. Recent log:" >&2
  journalctl -u movie-streamer -n 20 --no-pager >&2
  exit 1
fi
