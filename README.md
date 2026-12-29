# Swoop

A macOS menu bar app. Hold a key or click a button and talk, or type: Swoop looks at the screen, then clicks and
types for you. It gets its answers from the `claude` program on your Mac, signed in with your own subscription. It is
for personal use, and what it asks Claude counts against your plan.

## Status

Early. It builds and its automated tests pass on a Mac, but the tests use stand-ins for the screen, mouse,
microphone and `claude`. Not yet tried for real: clicking and typing, voice, the permission prompts, and how long
the models take to answer. Start in practice mode, and try it first where nothing can be lost.

## What you need

- macOS 14 or later, with Xcode.
- [Claude Code](https://claude.com/claude-code), installed and signed in. Swoop looks for `claude` in the usual
  folders, such as `~/.local/bin` and `/opt/homebrew/bin`, but not in `~/.claude`, and it has no setting for
  another place.

## Install

```bash
bash scripts/install.sh
```

To keep its permissions across updates, first run this once. It makes a signing certificate that stays on your Mac:

```bash
bash scripts/make-certificate.sh
```

The install command builds Swoop and puts it in the Applications folder. Open it from Launchpad or Spotlight. Run the same
command to update. If macOS then ignores a permission that looks granted, remove Swoop from that list in System
Settings and add it again.

To update later, choose **Update Swoop** in Swoop's menu. It shows what is new on `main`, then builds and installs
it from the folder you installed from. It runs whatever is on `main`, so keep `main` protected.

There is no Dock icon. Look for Swoop in the menu bar.

## Permissions

Choose the permissions entry in Swoop's menu for the first three.

- **Accessibility**: read the front window, click and type.
- **Screen Recording**: a picture of the screen when the window's text is not enough. It can show the whole
  display, including other apps' windows, and is sent to Claude.
- **Input Monitoring**: see double Escape.
- **Speech Recognition and Microphone**: talking. macOS asks the first time you hold the talk key
  or click the microphone; after allowing them, do it again if nothing happens. Speech is turned into text on your Mac.

With each request Claude is also sent the front app's name, window title and what is in that window,
**including text in fields and documents** (not what is in password fields). This happens in practice mode too.

Without the certificate from the install steps, macOS may ask for these again after each rebuild.

## Using it

- Talk: hold **Control+Shift+Space**, speak, let go.
- Or click the **microphone** in the command bar, speak, and click it again. It is filled while the microphone is on,
  and the menu bar shows a microphone too. Saying "stop listening" at the end, or after "and" or a pause, does the same
  as the second click. The microphone also goes off after 30 seconds without words, or after a minute in all; what you
  said is then put in the text field and not sent. Locking the screen turns it off and drops what you said.
- While you are still talking, Swoop already acts on a leading "open ..." for an app, or for YouTube, Google,
  Gmail, Google Maps or Google Calendar, for example "open Chrome and open YouTube". Everything else waits until
  you let go or click again.
- Talk during a task to hold it, then say "stop", "continue" or "resume", or a new request to replace it.
- Type: choose **Open command bar** in the menu, or open Swoop again from Launchpad.
- Stop: press **Escape twice**. This also turns off a microphone that you clicked on, and drops what you said.
- Using the mouse or keyboard pauses a task. **Resume** carries on.
- The menu has the model choice, **Practice mode** (still reads the screen and asks Claude, but
  only shows what it would do), spoken replies and **Keep talking** (see below).
  These are not saved: **practice mode is off each time Swoop starts**.

### Keep talking

New, and not yet tried with a real microphone. It is off until you choose **Keep talking** in the menu, and off again
each time Swoop starts. Then you can give one command after another without stopping: Swoop cuts what you say into
commands and carries them out one at a time, in order, while it listens on. The command bar lists them.

- Use the microphone button for this. While you **hold the key, only apps and websites are opened**; clicks, typing and
  scrolling wait until you have let go, because Control and Shift would change what they do.
- Say "and then", or pause, between commands. "Scratch that" drops the last one, "no, the second one" changes it,
  "wait" and "continue" hold and go on, and "stop" ends what was asked so far. **Escape twice** ends everything and
  turns the microphone off.
- Words such as "don't", "no", "stop" and "wait" hold everything from the first one on. After "wait", or "don't" with more
  words, nothing goes on until you say "continue" or choose **Resume**.
  "Stop the music" or "wait for the page to load" is a command of its own, and the rest goes on once you have said it.
  When it is not clear which you mean, as with "stop Spotify", it gets its own row and everything stays held.
- Commands that look like they delete, send, pay, close and so on, unclear ones, and everything after them wait until you
  have finished talking. So does every question: none is shown, and none can be answered by voice, while the
  microphone is on. With the button, 4 seconds of silence are the end when only such a command is left.
- When a command fails, or you answer no, the rest waits for "continue" or **Resume**, unless it only opens something.
- All commands of one recording together have the 40 steps of one task.
- The microphone goes off after 5 minutes with the button and 3 with the key, or after 30 seconds without words and
  with nothing under way. When Swoop is not sure of the end, what may be risky or incomplete, and what depends on it,
  goes to the text field and is not carried out.

What this changes for your privacy: each command, with what is in the front window at that moment, **goes to Claude
while you are still talking**, not when you let go. Swoop also hears other people and sound from the speakers, and may take
that for a command.

It knows English commands only. A pause in the middle of a sentence can cut it in two.

## Safety

Swoop asks before actions that look like they send, delete, pay, submit or quit. It is built not to type into
password fields, terminals or command windows, and takes at most 40 steps for a task. Claude is told to treat
text on the screen as information, not instructions, and that text cannot loosen the checks.

It does not ask just because it is unsure, for example when it could not read all of a window.

These checks have limits:

- When Swoop cannot read a button, it goes by what Claude says is there. If that is wrong, something could be sent,
  paid for or deleted without a question.
- **Editing inside a text box runs without a question**, including selecting all and deleting, cutting and
  saving. Closing a window with Command-W does too.
- They go by the words on a button. The words are known mainly in English, partly in German, French, Spanish,
  Italian, Portuguese and Dutch. A risky control with a harmless-looking label runs without a question.
- A terminal inside a code editor may not be recognised. Swoop may then ask, and type if you say yes.
- Telling Claude to ignore instructions on screen is not a guarantee. A hostile page could still steer it into
  actions that need no question.
- An amount that changes on screen after you were asked about a payment may go unnoticed.
- A window lying over a password field can mislead the check made at the moment of a click.

Watch what it does, and read each question before you answer it.

## Known gaps

- Clicks on the Dock or desktop may be refused.
- Clicking menu bar items is new and untried.

## Development

See `CLAUDE.md`. The checks are the scripts in `.github/scripts`.
