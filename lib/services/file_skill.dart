/// The skill that tells a computer's agents they can send files to Herdr Mobile. It needs nothing else there:
/// `hc` comes with herdr-core, and the label it sets is a delivery (`HerdrClientService.deliverLabel`).
///
/// It lives in each agent's own skills folder, so whether it's on is what the computer says, not a pref.
abstract final class FileSkill {
  /// Raise it with every change to [text] or [sendScript]: connecting then updates the older copies out there.
  static const version = 4;

  static const _mark = '<!-- herdr-mobile skill v';
  static const _binMark = '# herdr-mobile skill v';

  static const text = '''
---
name: herdr-mobile
description: Send a file from this computer to the user's phone through the Herdr Mobile app. Use it when the user asks to send, share or get a file (an APK, PDF, image, document, build...) on their phone, or to show them a picture (a plot, screenshot, render...) in your reply: they see it there when you write it as Markdown, ![title](/absolute/path.png). Works only in a Herdr terminal, where HC_TERMINAL_ID is set.
---
$_mark$version -->

# Show a picture in your reply

When a picture says it better, or the user asks to see one, write it in your reply as Markdown with its absolute path:

```md
![Latency by day](/home/me/project/latency.png)
```

- The app shows it there, in the chat, and larger when tapped. PNG, JPEG, GIF or WebP, up to 8 MB, on this computer;
  one on the web shows only as its address.
- Put `<` and `>` around a path with spaces: `![Plot](</home/me/my plots/a.png>)`.
- It is loaded when they see the chat, so leave the file where it is, and give a new version a new name.
- Nothing else to run: don't send the same picture with `herdr-send` too.

# Send a file to the user's phone

Run `herdr-send` with the file's path:

```sh
herdr-send /path/to/file
```

- If `herdr-send` isn't found, it is at `~/.local/bin/herdr-send`. If `HC_TERMINAL_ID` is empty, you aren't in a Herdr
  terminal and can't send files.
- For several files, run it once for each.
- The app offers the file in this terminal's chat, with an alert if the user has them on. It is downloaded later
  (a picture when they see the chat, anything else when they open it), so leave it where it is, outside any temporary folder you clean up.
- The command succeeding means the file is offered, not that it has arrived: say so, with its name and size.
- Send only what the user asked for, and never keys, passwords or other secrets unless they asked for that file.

Installed by Herdr Mobile, which updates it. Turn it off on this machine's page in the app.
''';

  static const _sendBody = r'''# Send a file to herdr-mobile by labelling a herdr-core terminal.
# Usage: herdr-send [-t <terminal>] <file> [title]
set -eu

term="${HC_TERMINAL_ID:-}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    -t)
      [ "$#" -ge 2 ] || { echo "herdr-send: -t requires a terminal address" >&2; exit 2; }
      term="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: herdr-send [-t <terminal>] <file> [title]"
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "herdr-send: unknown option: $1" >&2
      exit 2
      ;;
    *)
      break
      ;;
  esac
done

[ "$#" -ge 1 ] || { echo "Usage: herdr-send [-t <terminal>] <file> [title]" >&2; exit 2; }
[ -n "$term" ] || { echo "herdr-send: HC_TERMINAL_ID is not set (pass -t <terminal>)" >&2; exit 1; }

file="$1"
title="${2:-}"
[ -f "$file" ] || { echo "herdr-send: file not found: $file" >&2; exit 1; }

if command -v realpath >/dev/null 2>&1; then
  abs="$(realpath "$file")"
elif command -v readlink >/dev/null 2>&1 && readlink -f "$file" >/dev/null 2>&1; then
  abs="$(readlink -f "$file")"
else
  case "$file" in
    /*) abs="$file" ;;
    *) abs="$PWD/$file" ;;
  esac
fi

name="$(basename "$abs")"
size="$(stat -c%s "$abs" 2>/dev/null || stat -f%z "$abs" 2>/dev/null || wc -c < "$abs" | tr -d ' ')"
id="$(date +%s)_$$"

json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' | tr '\n' ' '
}

if command -v python3 >/dev/null 2>&1; then
  payload="$(python3 - "$id" "$abs" "$name" "$size" "$title" <<'PY'
import json, sys
id_, path, name, size, title = sys.argv[1:6]
obj = {"id": id_, "path": path, "name": name, "size": int(size)}
if title:
    obj["title"] = title
print(json.dumps(obj, separators=(",", ":")))
PY
)"
else
  eid="$(json_escape "$id")"
  epath="$(json_escape "$abs")"
  ename="$(json_escape "$name")"
  if [ -n "$title" ]; then
    etitle="$(json_escape "$title")"
    payload="{\"id\":\"$eid\",\"path\":\"$epath\",\"name\":\"$ename\",\"size\":$size,\"title\":\"$etitle\"}"
  else
    payload="{\"id\":\"$eid\",\"path\":\"$epath\",\"name\":\"$ename\",\"size\":$size}"
  fi
fi

hc_bin="$(command -v hc 2>/dev/null || true)"
if [ -z "$hc_bin" ] && [ -x "$HOME/.local/bin/hc" ]; then
  hc_bin="$HOME/.local/bin/hc"
fi
[ -n "$hc_bin" ] || { echo "herdr-send: hc not found" >&2; exit 127; }

exec "$hc_bin" label "$term" "herdr-mobile.deliver.$id=$payload"
''';

  static const sendScript = '#!/bin/sh\n$_binMark$version\n$_sendBody';

  /// The `sh` arguments that check (`check`), install (`on`) or remove (`off`) it. Prints `on` or `off`, as it's
  /// left; `check` also updates an older copy, and adds it for an agent installed since. A `herdr-mobile` skill
  /// or `herdr-send` without our mark is someone else's, and is left alone.
  static List<String> argv(String action) =>
      ['sh', '-c', script, 'herdr-mobile-skill', action, '$version', text, sendScript];

  static const script = r'''
action=$1 new=$2 text=$3 send=$4 failed=
ver() { sed -n 's/^<!-- herdr-mobile skill v\([0-9][0-9]*\) -->$/\1/p' "$1" 2>/dev/null | head -n 1; }
ver_bin() { sed -n 's/^# herdr-mobile skill v\([0-9][0-9]*\)$/\1/p' "$1" 2>/dev/null | head -n 1; }
bin="$HOME/.local/bin/herdr-send"
# ~/.agents is Codex's and OpenCode's.
each() {
  "$1" "$HOME/.agents/skills/herdr-mobile"
  if [ -d "$HOME/.claude" ]; then "$1" "$HOME/.claude/skills/herdr-mobile"; fi
  if [ -d "$HOME/.gemini" ]; then "$1" "$HOME/.gemini/config/skills/herdr-mobile"; fi
}
find_it() { [ -z "$(ver "$1/SKILL.md")" ] || state=on; }
put() {
  old=$(ver "$1/SKILL.md")
  if [ -z "$old" ] && [ -e "$1" ]; then return; fi
  if [ -n "$old" ] && [ "$old" -ge "$new" ]; then return; fi
  if mkdir -p "$1" && printf '%s' "$text" > "$1/SKILL.md.new" && mv "$1/SKILL.md.new" "$1/SKILL.md"; then :; else failed=1; fi
}
put_bin() {
  old=$(ver_bin "$bin")
  if [ -z "$old" ] && [ -e "$bin" ]; then return; fi
  if [ -n "$old" ] && [ "$old" -ge "$new" ]; then return; fi
  if mkdir -p "$HOME/.local/bin" && printf '%s' "$send" > "$bin.new" && chmod +x "$bin.new" && mv "$bin.new" "$bin"; then :; else failed=1; fi
}
drop() {
  [ -n "$(ver "$1/SKILL.md")" ] || return 0
  rm "$1/SKILL.md" || failed=1
  rmdir "$1" 2>/dev/null
}
drop_bin() {
  [ -n "$(ver_bin "$bin")" ] || return 0
  rm "$bin" || failed=1
}
state=off; each find_it
case $action in
  on) each put; state=off; each find_it; if [ $state = on ]; then put_bin; fi;;
  off) each drop; drop_bin;;
  check) if [ $state = on ]; then each put; put_bin; fi;;
esac
state=off; each find_it
echo $state
if [ "$failed" ] && [ "$action" != check ]; then exit 1; fi
exit 0
''';
}
