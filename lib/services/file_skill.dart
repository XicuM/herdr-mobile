/// The skill that tells a computer's agents they can send files to Herdr Mobile. It needs nothing else there:
/// `hc` comes with herdr-core, and the label it sets is a delivery (`HerdrClientService.deliverLabel`).
///
/// It lives in each agent's own skills folder, so whether it's on is what the computer says, not a pref.
abstract final class FileSkill {
  /// Raise it with every change to [text]: connecting then updates the older copies out there.
  static const version = 2;

  static const _mark = '<!-- herdr-mobile skill v';

  static const text = '''
---
name: herdr-mobile
description: Send a file from this computer to the user's phone through the Herdr Mobile app. Use it when the user asks to send, share or get a file (an APK, PDF, image, document, build...) on their phone. Works only in a Herdr terminal, where HC_TERMINAL_ID is set.
---
$_mark$version -->

# Send a file to the user's phone

Label your own terminal with the file's absolute path:

```sh
hc label "\$HC_TERMINAL_ID" "herdr-mobile.deliver.\$(date +%s)-1=/absolute/path/to/file"
```

- If `hc` isn't found, it is at `~/.local/bin/hc`. If `HC_TERMINAL_ID` is empty, you aren't in a Herdr
  terminal and can't send files.
- For several files, run it once for each, with another number in place of the `1`.
- The app offers the file in this terminal's chat, with an alert if the user has them on. It is downloaded later
  (a picture when they see the chat, anything else when they open it), so leave it where it is, outside any temporary folder you clean up.
- The command succeeding means the file is offered, not that it has arrived: say so, with its name and size.
- Send only what the user asked for, and never keys, passwords or other secrets unless they asked for that file.

Installed by Herdr Mobile, which updates it. Turn it off on this machine's page in the app.
''';

  /// The `sh` arguments that check (`check`), install (`on`) or remove (`off`) it. Prints `on` or `off`, as it's
  /// left; `check` also updates an older copy, and adds it for an agent installed since. A `herdr-mobile` skill
  /// without our mark is someone else's, and is left alone.
  static List<String> argv(String action) => ['sh', '-c', script, 'herdr-mobile-skill', action, '$version', text];

  static const script = r'''
action=$1 new=$2 text=$3 failed=
ver() { sed -n 's/^<!-- herdr-mobile skill v\([0-9][0-9]*\) -->$/\1/p' "$1" 2>/dev/null | head -n 1; }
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
drop() {
  [ -n "$(ver "$1/SKILL.md")" ] || return 0
  rm "$1/SKILL.md" || failed=1
  rmdir "$1" 2>/dev/null
}
state=off; each find_it
case $action in
  on) each put;;
  off) each drop;;
  check) if [ $state = on ]; then each put; fi;;
esac
state=off; each find_it
echo $state
if [ "$failed" ] && [ "$action" != check ]; then exit 1; fi
exit 0
''';
}
