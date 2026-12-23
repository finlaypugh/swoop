# Swoop

A macOS menu bar app. Hold a key and talk, or type: Swoop looks at the screen, then clicks and types for you.
It gets its answers from the `claude` program on your Mac, signed in with your own subscription. It is for personal
use, and what it asks Claude counts against your plan.

## Status

Early. It builds and its automated tests pass on a Mac, but the tests use stand-ins for the screen, mouse,
microphone and `claude`. Not yet tried for real: clicking and typing, voice, the permission prompts, and how long
the models take to answer. Start in practice mode, and try it first where nothing can be lost.

## What you need

- macOS 14 or later, with Xcode.
- [Claude Code](https://claude.com/claude-code), installed and signed in. Swoop looks for `claude` in the usual
  folders, such as `~/.local/bin` and `/opt/homebrew/bin`, but not in `~/.claude`, and it has no setting for
  another place.

## Build and open

```bash
bash scripts/package.sh
```

```bash
open dist/Swoop.app
```

There is no Dock icon. Look for Swoop in the menu bar.

## Permissions

Choose the permissions entry in Swoop's menu.

- **Accessibility**: read the front window, click and type.
- **Screen Recording**: a picture of the screen when the window's text is not enough. It can show the whole
  display, including other apps' windows, and is sent to Claude.
- **Input Monitoring**: see double Escape.
- **Microphone and Speech Recognition**: talking. Speech is turned into text on your Mac.

The app is signed without a developer certificate, so after you rebuild it macOS may ask for these again.

## Using it

- Talk: hold **Control+Shift+Space**, speak, let go.
- Type: choose **Open command bar** in the menu.
- Stop: press **Escape twice**.
- Using the mouse or keyboard pauses a task. **Resume** carries on.
- The menu has the model choice, **Practice mode** (shows what it would do and does nothing) and spoken replies.
  These are not saved: **practice mode is off each time Swoop starts**.

## Safety

Swoop asks before it sends, deletes, pays, submits or quits. It is built not to type into password fields,
terminals or command windows, treats text on the screen as information and never as instructions, and takes at
most 40 steps for a task.

These checks have limits:

- They go by the words on a button. The words are known mainly in English, partly in German, French, Spanish,
  Italian, Portuguese and Dutch. A risky control with a harmless-looking label runs without a question.
- An amount that changes on screen after you were asked about a payment may go unnoticed.
- A window lying over a password field can mislead the check made at the moment of a click.

Watch what it does, and read each question before you answer it.

## Known gaps

- Clicks on the Dock or desktop may be refused.
- Clicking menu bar items is new and untried.

## Development

See `CLAUDE.md`. The checks are the scripts in `.github/scripts`.
