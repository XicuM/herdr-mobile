import 'package:flutter/material.dart';

/// Newest first. Shown once after an update; add an entry when bumping the version in pubspec.yaml.
const changelog = <(String, List<String>)>[
  (
    '3.6.0',
    [
      'Stop working agents directly from the chat composer.',
      'Swipe past the last chat to open a new tab page.',
      'Send a free-text message to cancel an active agent question and reply directly.',
      'Render peer-to-peer messages as compact cards in chats, and show the machine name in the top bar subtitle when using multiple machines.',
      'Group hibernated agents inside their space sections with aligned wake buttons, and suppress notifications when waking an agent.',
      'Send one unified finished notification with the agent\'s last response.',
      'Serialize outbox uploads, add execution timeouts, and cap send retries for more reliable offline delivery.',
    ]
  ),
  (
    '3.5.0',
    [
      'Write messages offline: they wait on the phone and send in order once connected, with resumable chunked file uploads and better handling of slow links.',
      'One compact message box and control keys bar under the terminal, with a hidden message bar option and fixes for menus, split shells and text overflows.',
      'New Space info page to rename a space and set a local image or emoji icon.',
      'Chats change tabs with a smooth page swipe, and machine setup shows the SSH login command in a clearer card.',
    ]
  ),
  (
    '3.4.0',
    [
      'Multi-language support (English, Spanish, German, Catalan) across the UI and Android notifications, with a language selector in Settings.',
      'Agent hibernation and wake support (manual and configurable auto-hibernate when idle), plus hibernated agents in search.',
      'Dynamic OpenCode model and variant discovery with direct switching, including clearing a variant back to default.',
      'Redesigned Material 3 terminal extra keys bar with a Shift modifier and a stable layout across keyboard toggles.',
      'Git changes chip moved to the top bar, usage and tasks split in the composer, and smoother swipe-to-switch-tabs across the chat area.',
      'Improved worktree management (bare repos, unmerged-commit warnings, progress feedback) and aligned Agents, Spaces and Machines lists.',
      'Sound-only alerts when viewing the active pane (respecting Do Not Disturb and muted channels), Claude Skill expansion merging, /clear conversation tracking, and file-skill opt-in during machine setup.',
    ]
  ),
  (
    '3.3.0',
    [
      'Read replies and questions aloud (and stop reading) straight from their notification, with automatic language detection on Android.',
      'Redesigned Agents, Spaces and Machines tabs with swipe navigation and context menu.',
      'Combined usage quota, git changes and tasks into one pill in the message box.',
      'Pick a folder when creating a new space, and keep workspace order on the phone when Herdr desktop is absent.',
      'Always show the tab strip, even on single-tab workspaces.',
    ]
  ),
  (
    '3.2.0',
    [
      'The bottom bar has Inbox, Spaces and Machines. Spaces lists each computer\'s spaces with their agents; machines are switched and added on Machines. Assistant mode is gone.',
      'Reply to an agent that has finished straight from its notification, which now shows what it last said.',
      'Have replies read aloud: one with the speaker under it, or each as the agent finishes.',
      'Swipe an agent in the list to act on it at once, as in Gmail.',
      'Swipe the top bar\'s title or the message box\'s buttons sideways to go to the next chat.',
      'Pick the model and its reasoning effort together, and read an agent\'s plan in the chat.',
      'The control keys are a fixed grid with everything in sight, and an Enter key. Double-tap Ctrl to lock it.',
      'One button in the top bar switches between chat and terminal, and the usage is in the message box, after the model.',
      'Hold a message of yours to copy it or edit it again.',
      'Tap a line in Changes to quote it in your message.',
      'Agents started from the phone show in Herdr on every computer.',
      'Chats read more of what Antigravity, Codex and Claude Code write: how background tasks ended, failed commands and progress.',
    ]
  ),
  (
    '3.1.0',
    [
      'Switch between Assistant and Coder mode from the top left, or from the computer panel in Assistant mode.',
      'Pick several files at once to attach; they upload in parallel.',
      'One message box with its buttons inside it.',
      'Installs herdr-send alongside the file skill so agents can send files with one command.',
      'Refreshes git status on the active machine automatically and parses tab-separated Antigravity model lists.',
      'Fixes @-references for Antigravity, Settings titles and file alerts in Assistant mode, sub-machine queue draining, and accent swatch contrast.',
    ]
  ),
  (
    '3.0.0',
    [
      'Assistant mode: only your chats, on one computer, with no machines, spaces, tabs or git. Switch from the top left whenever you like: your agents keep running.',
      'Codex agents open as a chat too.',
      'When an agent asks you a question, answer it in the chat instead of in its terminal.',
      'Agents can send files to your phone: turn it on when the app offers it, or on the page of a machine, then ask for one. Open, install or share it from the chat.',
      'A file an agent sends stays in the chat where it was sent, and a picture shows there.',
      'See and change the agent\'s model from the message box: the list opens just above it. When Claude asks before it switches, answer there too.',
      'The message box is one row, with the terminal button and the model under it, and a new conversation shows its model too.',
      'Type / in the message box to see the agent\'s commands, with your own and your skills in Claude Code and OpenCode.',
      'The keyboard comes back after you attach a file.',
      'A message that ends with a file is sent, instead of staying in Claude\'s prompt.',
      'Images and files you sent show in your messages in the chat, several images as tiles, and open with a tap.',
      'An agent\'s to-do list is a count beside the model, under the message box: tap it to see the tasks.',
      'With alerts on, the app talks to your computers far less while it\'s in the background, to save battery. A chat whose agent is idle is checked less often too.',
      'Alerts come back by themselves after the phone has been without a signal, or the computer asleep.',
      'Projects show their logo as GitLab does, or their initial, in the list of agents too.',
      'At the end of a chat, the marks on the right point to your latest message.',
      'Files an agent reads in a row show as one box with their names.',
      'Where a conversation was compacted shows as one wavy line, with how much it shrank. Tap it for the summary.',
      'Hiding the message bar no longer hides it in the chat, where it is the only place to write.',
      'Usage colours are easier to read in the light theme.',
      'A slash command or an answer sent from the chat can no longer answer a permission prompt by accident.',
      'Worktrees are made and removed on the right computer, whichever is on screen.',
      'Showing a project\'s changes no longer gets in the way of an agent\'s commit.',
      'Changing the SSH target of a computer reached through another no longer loses it when the new one doesn\'t answer.',
      'Agents on a computer that can\'t be reached are dimmed and marked offline, and a connection that died is noticed within a minute.',
      'Adding a computer shows how connecting goes, with Retry, and can send the login command to it.',
      'The terminal\'s colours can be read in the light theme.',
      'Turning down the notification permission no longer makes the app ask again and again.',
      'Removing a computer from the search results no longer leaves an empty screen.',
      'The workspaces open from a button at the bottom right, within reach of your thumb, on the right side of the screen.',
      'The Undo bar no longer stays in the middle of the screen after the keyboard closes.',
      'The list of agents shows what each is about first, and its space under it.',
      'Spaces show their project\'s icon in place of a colour.',
      'Antigravity tabs are named after their conversation.',
      'A file being downloaded shows how far it is, and can be cancelled.',
    ]
  ),
  (
    '2.6.0',
    [
      'OpenCode agents open as a chat too. Their computer needs sqlite3 installed.',
      'A message you send while the agent is working waits as Queued and goes when it finishes its turn, or right away with Send now. It is kept on the phone, even if the app closes, and goes once the app is connected.',
      '/new and /clear start a new conversation without leaving the chat.',
      'Files you attach show above the message box before you send them: tap an image or a text file to see it full screen.',
      'The button between the chat and the terminal is now beside the message box.',
      'Long commands in the chat can be closed from their end, with buttons to copy the output or the command.',
      'The top bar shows the project\'s icon, or its initial, and how many files changed.',
      'Tabs made on the phone can be renamed.',
    ]
  ),
  (
    '2.5.2',
    [
      'Chats are kept on the phone: without a connection you can still open the list of agents and read the latest part of each chat. Settings, Chat clears them.',
      'Antigravity agents open as a chat too.',
      'Marks on the left of the chat jump between your messages: tap one, or slide along them to preview.',
      'Attach any file up to 8 MB, not just images: with the clip button in the message box, or from another app with Share.',
      'The Changes button shows how many lines were added and removed.',
    ]
  ),
  (
    '2.5.1',
    [
      'Drag sideways on the terminal to scroll the wide tables and code blocks Claude Code cuts off at the right edge.',
      'A tab whose agent is monitoring a background shell has a still blue ring around its logo.',
      'Usage and the new-tab list of agents now also work on computers without the Herdr app, once the herdr-usage program is installed there.',
    ]
  ),
  (
    '2.5.0',
    [
      'Claude agents open as a chat: your messages in bubbles, its replies formatted, and every command it ran, each opening to its full output. The button in the top bar switches to the terminal, and Settings picks which one agents open in.',
      'The chat never answers a permission prompt for you: when Claude needs you, Answer opens its terminal.',
      'Shells still running in the background show at the end of the chat.',
      'Settings is now a menu with a page for each topic, with a new one for the chat: text size, grouped commands and what it shows.',
    ]
  ),
  (
    '2.4.12',
    [
      'Fixed the black status bar strip on Android by making the status and navigation bars transparent and extending edge-to-edge into the display cutout.',
    ]
  ),
  (
    '2.4.11',
    [
      'Restored edge-to-edge layout on Android so the status bar matches the top bar again instead of showing a solid black bar.',
    ]
  ),
  (
    '2.4.10',
    [
      'Upgraded Android builds to Flutter 3.47.6 to pick up upstream text-field cursor and selection fixes.',
      'Stabilized the message box across live terminal updates by keeping its image-insertion configuration persistent.',
    ]
  ),
  (
    '2.4.9',
    [
      'Fixed Claude Code\'s input box and status line collapsing onto the top rows of the terminal.',
      'Fixed stuck bold text, underline-color leakage, zero-width emoji/combining offsets, right-edge wrapping, and missing strikethrough/invisible styles.',
      'Added synchronized output buffering (DEC 2026) to cut flicker, Noto Sans Symbols 2 fallback for UI glyphs, and fixed cursor/mode resets across reattaches.',
      'Increased terminal scrollback capacity to keep the full 2000 lines of history from herdr-core.',
    ]
  ),
  (
    '2.4.8',
    [
      'Fixed text that sometimes could not be selected or copied until you left the terminal and came back.',
      'Tapping a link opens it in the browser when it is behind text (as Claude Code\'s are), is http://, or is split over indented lines.',
      'Copied text keeps the gaps between columns.',
    ]
  ),
  (
    '2.4.7',
    [
      'Skipped stale Herdr spaces whose tabs have no live terminals left (such as an unopenable "workspace 1" left after its shell ended).',
    ]
  ),
  (
    '2.4.6',
    [
      'Removed the old long-press/right-click reorder menu on machines now that reordering lives in the Reorder machines dialog (for both machines and sub-machines).',
    ]
  ),
  (
    '2.4.5',
    [
      'Added a Reorder machines button beside + in the drawer header that opens a dialog with drag handles, grouped by parent.',
      'Fixed copying soft-wrapped lines (such as long paths or commands) from the terminal so they join without extra newlines or spaces.',
    ]
  ),
  (
    '2.4.4',
    [
      'Agents and terminals outside the Herdr desktop app now get a space per folder, named after it, instead of all sharing Loose terminals. Rename one to keep its name.',
    ]
  ),
  (
    '2.4.3',
    [
      'Removed the extra top margin above the tabs so the 36dp tab bar sits flush against the top bar.',
    ]
  ),
  (
    '2.4.2',
    [
      'Restored full-size 40dp top-rounded tabs without borders/divider lines and aligned the + button.',
      'Fixed the Changes sheet hanging on repositories with thousands of untracked files.',
    ]
  ),
  (
    '2.4.1',
    [
      'Top-rounded tabs: the active tab now joins seamlessly into the terminal below with its close button, matching Herdr\'s updated tab bar.',
    ]
  ),
  (
    '2.4.0',
    [
      'Spaces in the drawer take one line each, as in the Herdr desktop app: a coloured square, the name, and the branch on the right, so long names show in full.',
      'Give a space a colour from its menu, which now follows the desktop app\'s order. New spaces get the colour used least so far.',
      'Closing a space\'s last tab hides the space along with it until Undo goes away.',
    ]
  ),
  (
    '2.3.2',
    [
      'New spaces made without the Herdr desktop app are now their own folder-named spaces instead of landing in Loose terminals, and can be renamed.',
      'The app version is now shown directly in Settings\' top bar (tap it to open What\'s new).',
    ]
  ),
  (
    '2.3.1',
    [
      'The status bar has the top bar\'s colour again after you leave and reopen the app.',
    ]
  ),
  (
    '2.3.0',
    [
      'The usage sheet shows everything the herdr-usage mod knows: cost, the week\'s totals, balances, a limit reset on offer, and whether you\'re ahead of pace in each window.',
      'Agents\' summaries and times are easier to read, especially in the light theme.',
      'What\'s new reads more easily, and Settings has it, with every version.',
      'A machine that refuses this phone\'s key says where to find the login command.',
    ]
  ),
  (
    '2.2.4',
    [
      'Spaces in the drawer have a larger name and icon, with more room between them.',
    ]
  ),
  (
    '2.2.3',
    [
      'Settings leaves the terminal\'s top bar: it is on the agents list and in the drawer.',
    ]
  ),
  (
    '2.2.2',
    [
      'A machine that is connected no longer shows an error on its page.',
      'Settings is back on the terminal\'s top bar.',
      'Typing Enter on a hardware keyboard no longer slows the terminal down or repeats text.',
      'Large terminal repaints load faster.',
    ]
  ),
  (
    '2.2.1',
    [
      'The send button, typing into a terminal and scrolling full-screen agents work again.',
      'Find in a terminal is gone: it didn\'t work.',
    ]
  ),
  (
    '2.2.0',
    [
      'Pin agents to the top and mark them read or unread; the desktop sees the same. Long-press an agent for these, and pick what each swipe does in Settings.',
      'Helpers list under the agent that started them, and fold away under a row that counts them.',
      'Tap a file path in a terminal to read the file at that line, or a terminal\'s address (t7) to go to it.',
      'Rename tabs, and panes in a split, from a tab\'s menu.',
      'See a space\'s uncommitted changes from the terminal, and make spaces and tabs without the Herdr desktop app.',
      'An agent that finishes while you\'re on the list now shows as Done.',
    ]
  ),
  (
    '2.1.0',
    [
      'The new-tab button offers the agents installed on that computer, as Herdr does.',
      'With Tailscale SSH asking to approve this phone, its machine\'s page has an Approve button.',
      'Agents show Monitoring… again while a background shell they started runs, and Idle once you\'ve seen their finished turn.',
      'Recent messages float over the terminal instead of shrinking it.',
      'New agent logos, and Codex has its own.',
    ]
  ),
  (
    '2.0.0',
    [
      'Herdr Mobile now talks to herdr-core, the runtime under the Herdr desktop app, over SSH: no herdr-bridge, no token. Add each computer again by its SSH target (user@host), and put this phone\'s key (on the machine\'s page) in its ~/.ssh/authorized_keys, or use Tailscale SSH.',
      'Spaces and tabs are the Herdr app\'s: new, rename, close and reorder ask the app on that computer, so its window must be open there.',
      'Scrolling a terminal is instant: its history now comes with it, and full-screen agents get the wheel.',
      'Usage comes from the herdr-usage mod on the desktop.',
      'Gone with the bridge: files sent by agents, worktrees, git branches and "monitoring".',
    ]
  ),
  (
    '1.22.8',
    [
      'Closing agents from the list, one or several, offers Undo again.',
    ]
  ),
  (
    '1.22.7',
    [
      'The agents list\'s top bar keeps the list\'s own colour while scrolling instead of changing shade.',
      'Amp agents show the Amp logo.',
    ]
  ),
  (
    '1.22.6',
    [
      'Add SSH machines directly from the machines list.',
      'Externally added Herdr machines appear automatically.',
    ]
  ),
  (
    '1.22.5',
    [
      'Follows your phone\'s Material You colors as they are: a white or grey system accent no longer turns the buttons blue.',
    ]
  ),
  (
    '1.22.4',
    [
      'The "Take over" banner stays when another client holds the pane, instead of vanishing as the error appears.',
    ]
  ),
  (
    '1.22.3',
    [
      'Undoing a close takes you back to the pane you had open.',
      'The two-finger swipes (sideways between agents, down to close the tab) are gone; pinch-zoom stays.',
    ]
  ),
  (
    '1.22.2',
    [
      'Keyboard navigation: Alt+K and Alt+J fallback scrolling for keyboards without PageUp/PageDown.',
    ]
  ),
  (
    '1.22.1',
    [
      'Keyboard navigation: Alt+N opens a new tab alongside Alt+T.',
      'Synchronize theme with Omarchy colors on Linux desktop.',
    ]
  ),
  (
    '1.22.0',
    [
      'Keyboard navigation: Alt+W closes the active tab/pane.',
      'Alt+A jumps to agents needing attention.',
      'Shift+PageUp / Alt+PageUp and Shift+PageDown / Alt+PageDown scrolls conversation history; Home/End jumps to top/live output.',
      'Workspace drawer starts cycling from the currently active workspace, and Space opens the workspace actions menu.',
      'Alt+I and Esc properly return focus to the terminal from the message input.',
    ]
  ),
  (
    '1.21.1',
    [
      'Alt+↑/↓ traverses agents in the order shown on the agents page.',
    ]
  ),
  (
    '1.21.0',
    [
      'Fix Alt shortcuts (switching tabs, stepping agents, new tab) triggering twice in wide/desktop view.',
      'Open the machine\'s settings page directly by tapping the machine chip in the terminal.',
      'Tap the workspace name in the terminal header to open the workspaces panel.',
      'Attach images using each agent\'s native mention syntax.',
    ]
  ),
  (
    '1.20.0',
    [
      'Tap https links in the terminal to open them directly in the browser.',
      'Tapping an agent notification navigates straight to its terminal.',
      'Message history and slash commands are scoped per workspace, with swipe-to-delete in recent messages.',
    ]
  ),
  (
    '1.19.0',
    [
      'Swiping an agent left or right reveals a Close or Mute button to press, preventing accidental actions.',
      'Closing an agent from the list closes directly without an Undo snackbar; tabs and workspaces retain Undo.',
      'Tabs reorder by dragging along the strip, and Undo snackbars in the terminal view sit above the message bar.',
    ]
  ),
  (
    '1.18.1',
    [
      'Deleting a worktree checkout asks first, in one question that warns uncommitted work goes with it, and offers no Undo.',
      'The ongoing notification counts monitoring agents apart from idle ones, as the agents list does.',
    ]
  ),
  (
    '1.18.0',
    [
      'Agents can send you files (herdr-bridge send, bridge 0.4.0): an alert with Install or Open, and a card above the agent\'s message box. An APK opens the installer.',
      'The agents list shows a file an agent sent under its name until you open or dismiss it.',
    ]
  ),
  (
    '1.17.1',
    [
      'A tab whose agent is waiting on background monitors shows it in its ring, as the agents list does.',
    ]
  ),
  (
    '1.17.0',
    [
      'Pair a machine from the herdrmobile://pair link that install.sh --phone shows: paste it in the Address field, or scan its QR code (Android).',
      'Branches show ↑ commits to push and ↓ to pull, in the drawer, the search results and the terminal\'s top bar; a workspace can hide its worktrees.',
      'Images paste into the terminal with Ctrl+V and are sent as they were copied, without re-encoding.',
      'With text selected, Ctrl+C copies it; Alt+Up and Alt+Down step through agents.',
      'Dragging a tab shows a line where it will land, and an agent keeps its change time across restarts.',
    ]
  ),
  (
    '1.16.0',
    [
      'The workspaces menu mirrors herdr\'s own sidebar: rename, close or close group, new/open worktree, and delete worktree checkout.',
      'A pane herdr couldn\'t restore shows why in place of the terminal, and the open tab\'s menu can clear it.',
      'Copying in a pane puts the text on the clipboard (OSC 52).',
      'Unreachable SSH machines say why, and say to run herdr machine reconnect when SSH wants a password or MFA.',
    ]
  ),
  (
    '1.15.1',
    [
      'The recent-messages panel has a single close button, and its slash commands sit at the bottom.',
      'Antigravity\'s quota counts only Gemini: its Claude and GPT tiers are listed under "Other models" in the usage sheet.',
    ]
  ),
  (
    '1.15.0',
    [
      'Worktrees: one dialog makes a new branch (from the main checkout or the worktree you\'re in) and opens the existing ones.',
      'A worktree can be closed, keeping its checkout to open again, or deleted; one with uncommitted changes asks before deleting them.',
      'Errors from herdr read as its message instead of raw JSON.',
      'An agent on a machine reached over SSH shows its usage too.',
      'A Linux desktop build, for x86_64 and arm64, comes with each release.',
    ]
  ),
  (
    '1.14.4',
    [
      'Recent messages now stay above the message box, which filters them as you type: tap one to edit and send, or a /command to resend it at once.',
      'A raised keyboard stays up when switching to the control keys, typing straight into the terminal.',
      'Settings can make Enter send the message instead of a new line (Shift+Enter still breaks the line).',
      'Swiping down with two fingers together closes the current tab, undoable like closing it from its menu.',
    ]
  ),
  (
    '1.14.3',
    [
      'Tapping the terminal no longer swaps in the control keys: it only clicks, and the bar is back to a CTRL label with the command-key button beside the message box.',
      'The history sheet keeps your recent slash commands (/models…) for one-tap resend instead of fixed quick replies.',
    ]
  ),
  (
    '1.14.2',
    [
      'The control keys bar shows ⌘ instead of a stale CTRL label.',
    ]
  ),
  (
    '1.14.1',
    [
      'Opening a pane the desktop is viewing no longer steals it and flickers taken-over warnings: it shows an "Another client is viewing this pane" banner with a Take over button instead, retrying quietly in the background.',
    ]
  ),
  (
    '1.14.0',
    [
      'Attach images from the message box: they upload to the bridge and drop an @-reference in to review and send.',
    ]
  ),
  (
    '1.13.1',
    [
      'An agent waiting on background monitors now shows sky-blue Monitoring… instead of Idle in the agents list.',
    ]
  ),
  (
    '1.13.0',
    [
      'Tapping the terminal opens the keyboard at once, with the control keys in place of the message box, and clicks in terminal apps that use the mouse.',
      'The keyboard button shows or hides the keyboard beside the control keys; the message button returns to the message box.',
      'The control keys scroll sideways when they don\'t fit, and a double-tap no longer selects a word.',
      'Shift+Enter in the terminal adds a new line instead of sending.',
      'A pane you come back to keeps its place in the history, unless its agent has moved on since.',
    ]
  ),
  (
    '1.12.6',
    [
      'Nest each worktree under one parent in the drawer and fix open-worktree reload.',
      'Prioritize active pane working directory for workspace git branch resolution in bridge.',
    ]
  ),
  (
    '1.12.4',
    [
      'Fixed worktree creation when initiating from another linked worktree.',
    ]
  ),
  (
    '1.12.3',
    [
      'In the message box, Enter inserts a newline and Ctrl+Enter (or the Send button) sends the message.',
      'Shift+Enter in the terminal sends a newline.',
    ]
  ),
  (
    '1.12.2',
    [
      'The machines panel in landscape wide mode now opens as a slide-in overlay drawer, matching the mobile and workspaces drawer behavior.',
    ]
  ),
  (
    '1.12.1',
    [
      'Antigravity quota limits in the usage panel are now ordered with the 5-hour session window before the weekly window.',
    ]
  ),
  (
    '1.12.0',
    [
      'Terminal connection resilience: automated heartbeat pings, exponential reconnect backoff, and queuing typed messages while reconnecting.',
      'A reconnecting overlay appears when a pane connection drops, preserving the last rendered frame.',
      'Add remote SSH machines directly under any configured bridge.',
      'Fixed message bar send button layout sizing.',
    ]
  ),
  (
    '1.11.0',
    [
      'Multi-provider live quota and token tracking for Claude, Codex, Antigravity, Grok, OpenCode, Copilot, Cursor, OpenRouter, and DeepSeek.',
      'A floating top pill with Undo when closing agents, tabs, or workspaces.',
      'Held-and-lifted context menus with haptic feedback, and smooth reordering for machines and workspaces.',
      'Detailed machine connection diagnostics and clearer socket error messages.',
      'Improved background notifications with workspace context in headers and expandable multi-machine status.',
    ]
  ),
  (
    '1.10.2',
    [
      'The usage chip on the terminal\'s top bar now displays the remaining quota percentage (e.g. 54%) beside the agent logo instead of the lightning icon.',
      'The machine indicator in the terminal top bar is now a matching pill for visual consistency.',
    ]
  ),
  (
    '1.10.1',
    [
      'The usage button on the terminal\'s top bar shows the agent\'s logo beside ⚡, on a chip tinted by how much of its quota is used.',
    ]
  ),
  (
    '1.10.0',
    [
      'Swipe sideways with two fingers on the terminal (or two fingers on a laptop\'s touchpad) to go to the next or previous agent. The agents on either side peek in while you swipe; let go past the tick to switch.',
      'Copying works better: holding a finger on the text no longer brings up the keyboard and moves the text away. The keyboard opens when a quick tap lifts, the selected text holds still until you copy it, and its two handles adjust it.',
      'With the message box typed in, tapping the terminal puts the keyboard away instead of quietly typing into the terminal.',
      'Workspaces and machines have a ⋮ menu to move them up or down, and a long-press drags them. The current tab has a ⋮ menu to move or close it.',
    ]
  ),
  (
    '1.9.0',
    [
      'Alt key navigation shortcuts for hardware keyboards: Alt+Left/Right to switch tabs, Alt+1..9 to jump directly to a tab, Alt+Up/Down to switch workspaces, and Alt+O to jump to agents needing attention.',
      'Shortcut keys to trigger search (Alt+G), workspaces drawer (Alt+B), machines panel (Alt+M), and toggle message input focus (Alt+I).',
      'The bridge now binds to 0.0.0.0 by default, authenticating all incoming traffic via token for streamlined Tailscale and local access.',
    ]
  ),
  (
    '1.8.1',
    [
      'herdr-bridge\'s token is now short, like K3MF-9QXA, and can be typed in any case. A token made before still works; to get a short one, delete ~/.config/herdr-bridge/token and restart the bridge.',
    ]
  ),
  (
    '1.8.0',
    [
      'herdr-bridge now asks for a token, so nobody else on your computers or your tailnet can use it. Update the bridge, run herdr-bridge --print-token there, and enter it when editing the machine (tap it in the machines panel).',
      'The ⚡ usage sheet shows only what the agents\' own files record: today\'s tokens, prompts and model, and Codex\'s real rate limits. Claude\'s limits aren\'t on disk, so they no longer show made-up percentages.',
    ]
  ),
  (
    '1.7.2',
    [
      'The time on an agent in the list lines up with its summary.',
    ]
  ),
  (
    '1.7.0',
    [
      'A new home screen, like a chat list: every agent on every machine, the ones that need you first and in bold. Each shows its summary on top, and under it its workspace, tab and status ("Working…" while it works), with its logo and when it last changed.',
      'Swipe an agent right to mute it, left to close it (with Undo), or long-press to pick several.',
      'An agent\'s terminal is headed the same way. Tap the header for the workspace\'s actions; the menu mutes, renames the tab or closes the agent. Back returns to the list.',
      'Swiping the message bar now goes on to the agents of your other machines.',
      'The computer icon, top right and green while one is connected, opens a panel with your machines: how each is doing, a switch to turn it on or off, + to add one, and tap one to edit or remove it. Settings no longer lists them.',
      'Errors show on every screen, not only in a terminal.',
      'The accent colour follows your wallpaper (Material You, Android 12+) unless you pick one in Settings.',
      'Each agent keeps its own unsent message while you go to another.',
      'Copied text loses the trailing spaces herdr pads each row with, and lines an agent wrapped are joined again.',
      'The ☰ menu lists every machine\'s workspaces with their worktrees, and Settings: tap one to open it, long-press for its actions, drag to reorder; the + by a machine\'s name opens a new workspace there.',
      'The search bar on top finds agents, workspaces, worktrees, tabs and machines by name, branch, place or status ("needs you").',
      'Easier on the battery: a machine that can\'t be reached is retried less and less often (every few minutes at most), while the app is closed the connection is checked less often, and herdr-bridge no longer sends an update every second or two while an agent works (update it too).',
      'The ⚡ by the message box shows the agent\'s usage: how much of each rate limit is left, when it resets, and today\'s tokens and prompts.',
      'Swipe up on the message bar for your recent messages; with a keyboard, ↑ and ↓ in the message box go through them.',
    ]
  ),
  (
    '1.6.0',
    [
      'This version is signed with a new, permanent key, so it had to be installed fresh. From now on updates install over each other and keep your machines and settings.',
      'The machines saved in a computer\'s herdr (herdr machine) appear under it, reached over SSH from that computer: they need neither Tailscale nor herdr-bridge. One that can\'t be reached says why.',
      'Light and dark themes and an accent colour, in Settings. The volume keys can send ↑/↓ instead of changing the font size.',
      'Long-press and drag a tab onto another to move it, or onto the bin that replaces + to close it. Long-press and let go to rename it.',
      'Deleting a workspace or worktree no longer asks first.',
      'The connection notification has a Disconnect button.',
      'When a terminal can\'t be opened, it says why.',
      'Agents that need you are counted as "needs you", as in the alerts.',
      'Fixes: going back to live after scrolling back now always reaches the bottom; a held arrow key no longer keeps repeating when another is pressed; an agent in a reused pane no longer misses its "Finished" alerts.',
    ]
  ),
  (
    '1.5.1',
    [
      'Showing a disconnected machine no longer connects it, and no longer shows its old tabs and workspaces.',
    ]
  ),
  (
    '1.5.0',
    [
      'Tabs: the top bar shows the workspace\'s tabs like a browser\'s, each with its label and its agents, the current one joined to the terminal. Tap one to switch, + for a new one, long-press to rename or close it.',
      'The menu button at the top left opens the workspaces, with the machines and Settings below them.',
      'Swipe the message bar left or right to go from agent to agent, across workspaces; past the last agent it wraps back to the first.',
      'In the agent list, the bell mutes an agent so it never alerts you, and the X closes it.',
      'The agents button right of the message box shows how many agents are running, badged with how many elsewhere are waiting for you.',
      'The message bar and the current tab take the colour of the app in the terminal.',
      'The history button in the message box offers your earlier messages to edit and resend, and quick replies (yes, no, /clear…) that send with one tap.',
      'Needs the updated herdr-bridge for closing agents. Its start script now listens on the computer\'s Tailscale IP only.',
    ]
  ),
  (
    '1.4.0',
    [
      'Agents: the circle left of the message box shows how many agents are running; tap it for the list, the ones waiting for you first, and tap one to jump to it. Its badge shows the most urgent status elsewhere, with a count when agents are blocked.',
      'Tabs: the dots above the key bar show where you are among the workspace\'s tabs, coloured by their agents. Swipe up on the message bar (or tap the dots) to switch, create, rename or close tabs, or pick a split pane.',
      'Swipe the message bar left or right to slide to the next or previous tab; swiping past the last tab opens a new one.',
      'Tap the title (or ☰) for workspaces. Long-press a workspace for its actions.',
      'Material 3 look throughout.',
      'Agent status colours match herdr: yellow working, red waiting for you, green finished, grey idle.',
      'While scrolled back through history, a ↓ button at the bottom (or typing anything) jumps back to live.',
      '› in the message box offers quick replies and your earlier messages.',
      'Several machines can be connected at once. Tap the machine chip in the top bar for a panel with each machine\'s status; connect or disconnect each one on its own, and tap one to show it.',
      'Alerts come from every connected machine. Disconnected machines stay off, even after a restart, to save battery.',
      "Edit a saved machine's name or address in Settings (tap it). Add one with a single address field (host or host:port).",
      'Opening a pane on the phone marks it seen in herdr, so a finished agent goes from done to idle, and the desktop follows to that pane.',
      'Needs the updated herdr-bridge for renaming tabs and marking panes seen.',
    ]
  ),
  (
    '1.3.1',
    [
      'Fixed the app getting stuck on "Connecting…" after the phone wakes from sleep.',
    ]
  ),
  (
    '1.3.0',
    [
      'Notifications: get an alert when an agent needs you or finishes, even with the app closed. Tap it to open that pane.',
      'An ongoing notification shows which machine you are connected to and how many agents are working or waiting.',
      'The first launch asks to allow notifications and background use. Turn alerts off under Settings → Notifications.',
      'Needs the updated herdr-bridge. The bridge no longer sends ntfy or Pushover alerts.',
    ]
  ),
  (
    '1.2.0',
    [
      'A message box under the terminal: type with autocorrect, swipe and voice input, and send it to the pane (empty sends Enter).',
      'A simpler key bar: ESC, ^C, TAB, ⇧TAB, CTRL and arrows. CTRL now works, also with the phone keyboard. Hold an arrow to repeat it.',
      'A ⚠ count in the top bar jumps to agents waiting for input in other panes. The waiting banner now sends Enter/Esc.',
      'Scroll back through the full pane history kept by herdr (needs the updated herdr-bridge).',
      'Pinch to change the font size. Long-press to select text, then tap copy next to the message box.',
      'A "Connecting…" strip shows while the bridge is unreachable, and failed actions now show an error.',
      'Machines can have names, and any machine can be removed in Settings.',
      'Switching panes or machines starts from a clean screen; bigger tap targets in the drawer.',
    ]
  ),
  (
    '1.1.0',
    [
      'Multiple machines: add every computer running herdr-bridge and switch between them from the machine menu (top right) or the drawer.',
      'The machine menu is always available, even when not connected.',
      'Welcome guide on first launch and this changelog after updates.',
    ]
  ),
];

/// [entries] as the "What's new" dialog and the Settings page show them: each version a heading in the
/// primary colour, its notes bulleted with a hanging indent so a wrapped line stays clear of the bullet.
class ChangelogView extends StatelessWidget {
  final List<(String, List<String>)> entries;
  const ChangelogView(this.entries, {super.key});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, (version, notes)) in entries.indexed) ...[
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 20, bottom: 8),
            child: Text(version, style: text.titleSmall?.copyWith(color: scheme.primary)),
          ),
          for (final n in notes)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('•  ', style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                  Expanded(child: Text(n, style: text.bodyMedium)),
                ],
              ),
            ),
        ],
      ],
    );
  }
}
