# 🐮 Herdr Mobile

<p align="center">
  <strong>Your coding agents, in your pocket.</strong><br>
  Every agent on every computer running <a href="https://herdr.dev">Herdr</a>, listed like chats: see which need you, open their terminal, answer.
</p>

<p align="center">
  <a href="https://github.com/XicuM/herdr-mobile/releases"><img src="https://img.shields.io/github/v/release/XicuM/herdr-mobile?color=blue&label=release" alt="Release"></a>
  <img src="https://img.shields.io/badge/Flutter-3.24+-02569B?logo=flutter&logoColor=white" alt="Flutter">
  <img src="https://img.shields.io/badge/Tailscale-Ready-4E73DF?logo=tailscale&logoColor=white" alt="Tailscale">
  <img src="https://img.shields.io/badge/Platform-Android%20%7C%20Linux-3DDC84?logo=android&logoColor=white" alt="Android and Linux">
</p>

---

<p align="center">
  <img src="docs/screenshots/agents_home.png" width="24%" alt="Every agent, the ones that need you first" />
  <img src="docs/screenshots/terminal_view.png" width="24%" alt="An agent's terminal, its tabs and the message box" />
  <img src="docs/screenshots/workspaces_drawer.png" width="24%" alt="Machines and their spaces, with git" />
  <img src="docs/screenshots/add_machine.png" width="24%" alt="Adding a machine by its SSH target" />
</p>

---

## ✨ Features

- 💬 **Agents like chats**: every agent on every machine in one list, in Herdr's sections (Needs you, Done,
  Working, Monitoring, Idle), each with its summary and how long ago it changed. Helpers fold under the agent
  that started them. Search finds agents, spaces, tabs and machines.
- 👆 **Swipe and select**: swipe a row to mark it read or unread, or to close it (pick what each side does in
  Settings: read, pin, mute, close). Long-press to select several. Pins and read marks are Herdr's, so the
  desktop sees them too. Closing is undoable.
- ⚡ **The real terminal**: each agent's terminal is streamed from herdr-core with its history, so scrolling back
  is instant. Its tabs, and the panes of a split, sit under the top bar as chips. Tap a link to open it, a file
  path to read the file at that line, or a terminal's address (`t7`) to go there. Pinch to zoom.
- 🗨️ **Or a chat**: Claude Code agents open as a conversation (or in the terminal: pick in Settings), your messages in bubbles and its replies and every
  command it ran below them, each opening to its full output. Its terminal is one tap away.
- ⌨️ **Two ways to type**: a message box with autocorrect and voice, sent as one paste plus Enter, with a draft
  per terminal, your sent messages and recent slash commands one tap away, and pictures picked, pasted or
  shared from other apps. Or type straight into the terminal, with a row of keys (`Esc`, `^C`, `Tab`, `⇧Tab`,
  `Ctrl`, arrows).
- 🔔 **Alerts**: Android notifications the moment an agent needs you or finishes, from a background service
  that keeps the machines connected.
- 🌐 **Many machines**: every computer you add over SSH, and every machine its herdr-core reaches, connected at
  once. Turn each on or off from the drawer.
- 📂 **Spaces, tabs and git**: the Herdr app's spaces with their branch and ↑↓ against upstream, worktrees
  nested under their repo (new, open, remove), a read-only view of a space's changes, and new tabs for the
  agents installed there. Rename, reorder and close, all undoable.
- 📊 **Usage**: the agent's quota left, from [herdr-usage](https://github.com/XicuM/herdr-usage) on the machine,
  with or without the Herdr app. It also finds the agents a new tab offers where there's no app.
- 📱 **Phone, tablet and desktop**: on a tablet the list and the terminal sit side by side. There's a Linux
  desktop build too. Material You colours, light or dark.

<p align="center">
  <img src="docs/screenshots/tablet.png" width="80%" alt="On a tablet, the list and the terminal side by side" />
</p>

---

## 📱 Setup

1. Install the [Herdr app](https://herdr.dev) (or just herdr-core) on each computer, and turn SSH on there.
2. Make sure the phone reaches it, e.g. both on the same [Tailscale](https://tailscale.com) network.
3. Get the latest APK from [**Releases**](https://github.com/XicuM/herdr-mobile/releases) (the Linux build,
   `herdr-mobile-linux-{x86_64,aarch64}.tar.gz`, is there too).
4. Open the app, tap **☰**, then **+** beside **Machines**, and give the computer's SSH target: `me@laptop`
   (Tailscale MagicDNS) or `me@100.x.y.z`, with `:port` if SSH isn't on 22.
5. Tap **Copy login command** and run it once on that computer: it adds the phone's key to
   `~/.ssh/authorized_keys`. With [Tailscale SSH](https://tailscale.com/kb/1193/tailscale-ssh) on, skip this.
6. To get files from your agents, tap **Turn on** when the app offers it, or switch on **Agents can send files
   here** on the machine's page (tap its name in **☰**). It adds a small skill to the agents there, so you can ask
   any of them to "send it to my phone".

Machines that computer's herdr-core reaches (`hc machine ls`) show up under it by themselves. To add one only
that computer can reach, pick it under **Connect from** when adding.

---

## 🏗️ Architecture

```text
┌─────────────────┐            SSH            ┌──────────────────────────┐
│  Herdr Mobile   │ ◄───────────────────────► │ herdr-core (hc connect)  │ ── its own machines (hc machine add)
│  (Flutter)      │   herdr-core's framed     │ + the Herdr desktop app  │
└─────────────────┘   JSON-RPC protocol       └──────────────────────────┘
```

The app speaks [herdr-core](https://github.com/herdrdev/herdr-core)'s own API: it dials each computer over SSH and runs
`herdr-core connect` there, as herdr-core itself dials the machines it adds. Nothing else runs on the computer.

- **Agents** are the terminals whose programs report their status (`hc ls`), live through `events.subscribe`.
- **Spaces and tabs** are the [Herdr app](https://github.com/herdrdev/herdr-app)'s layout (its `herdr-app` document).
  Changing them runs `herdr-app do …` on that computer. Without the app's window open there, new tabs and spaces
  and closing still work through herdr-core alone; renaming and moving need the app.
- **Terminals** stream with `terminal.attach`: the program's real output, its history included.

The last version for herdr-bridge (Herdr TUI) is on the [`bridge`](https://github.com/XicuM/herdr-mobile/tree/bridge) branch.

---

## 🔒 Security & Networking

- **SSH only**: the app opens no port and needs no server of its own; it logs in like any SSH client.
- **Its own key**: an ed25519 key made on the phone, kept in the app's private storage (no Android backups).
- **Host keys** are trusted on first use and checked after; a changed one stops the connection until you forget it on
  the machine's page.
- **Tailscale first**: reach your computers over your Tailnet; exposing SSH to the internet isn't needed.

---

## 🤝 Contributing & Development

```bash
flutter pub get
flutter run
flutter analyze
flutter test        # test/hc_live_test.dart talks to this computer's herdr-core when it has one
```

On Linux, `local` as a machine's target is this computer's own herdr-core, with no SSH.

---

## License

[GPL-3.0-or-later](LICENSE)
