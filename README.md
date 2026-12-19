# Chat Fold

This is an addon for World of Warcraft: Forever.
It folds runs of system, addon, experience and loot lines in chat under one line you can click to read them.

## Description

Some chat lines arrive in bursts: friends coming online, addon output, experience from discoveries, loot.
A guild or party message that lands in the middle of a burst scrolls out of view.

Chat Fold leaves the newest three lines of a burst showing and puts the older ones under a fold line:

    12:01 [Guild] Tia: anyone for Deadmines?
       » See 14 Addon, System and Progress messages
    12:03 Discovered Sen'jin Village: 5 experience gained
    12:03 [Red Nanaki] has come online.
    12:04 Loadout Manager: switched to Fishing

(The lines above are made up.)

- Click the fold line to open it. The folded lines appear under it, twelve at a time, with `[Earlier]` and `[Later]` links when there are more. Click `« Hide` to close it again.
- The fold line names the kinds of message it holds, the kind with the most lines first. Past three kinds it ends with `and more`.
- A run is any unbroken series of lines whose kinds are switched on. A line of a kind that is switched off is never folded and ends the run, so with the defaults a guild message always stays on screen.
- As more lines of the run arrive, the oldest visible one joins the fold above it.

## Settings

`/chatfold` opens the settings window. It is also in the addon list on the minimap.

- A checkbox turns folding of new lines on and off.
- Two sliders set how many of the newest lines stay showing (1 to 20, default 3) and how many lines an open fold shows at a time (4 to 40, default 12).
- Each kind of message has a checkbox:

| Kind | Covers | Folds by default |
|---|---|---|
| System | notices, friends logging in and out, channel joins | yes |
| Addon | lines printed by addons | yes |
| Progress | experience, honor, reputation, skill | yes |
| Loot | loot, money, currency | yes |
| Achievement | achievements | no |
| NPC | NPC speech | no |
| Channel | General, Trade and other numbered channels | no |
| Say | say, yell, emotes | no |
| Whisper | whispers | no |
| Party | party chat | no |
| Raid | raid chat and raid warnings | no |
| Instance | instance chat | no |
| Guild | guild and officer chat | no |
| Other | anything else | no |

- `Fold now` closes every open fold and folds every run in every chat window whole, including the newest lines. It works while folding of new lines is switched off.

The same settings have slash commands: `/chatfold on`, `off`, `now`, `keep 5`, `page 20`, `guild` (or any other kind, to switch it), and `status` to list them all.

## How it changes chat

Chat Fold never clears a chat window or adds the lines back.
It removes the folded lines and rewrites one line in place, using two functions the game gives addons for editing a chat window.
Opening a fold rewrites that one line into a block of several lines, so the lines around it do not move.

[EllesmereUI](https://github.com/EllesmereGaming/EllesmereUI)'s chat draws its own copy of each chat window.
Chat Fold makes every change to both copies.
Before each change it checks that the lines are where it expects them, and if they are not it changes nothing.
If a change does not do what was asked, folding turns itself off until the next `/reload` and says so in chat. `/chatfold debug` shows what it found.

## Limits

- Nothing folds in a window while you are scrolled up in it. It catches up when you return to the bottom.
- A chat window opened after login is not folded until the next `/reload`.
- Folds do not survive a `/reload`.
- The combat log is left alone.
- Inside instances the game hides the text of some chat lines from addons. Such a line is never folded and ends the run.
- It has been used in game with EllesmereUI's chat. With the game's own chat it has only been run against a test script (`lua5.1 tests/harness.lua`), and with other chat addons not at all.

## Installation

1. Download the ZIP from GitHub (Code > Download ZIP) and extract it.
2. Rename the folder from `ChatFold-main` to `ChatFold`.
3. Move it into `World of Warcraft/_forever_/Interface/AddOns/`.
4. Restart the game.

## Feedback

Bug reports and requests go in the [issue tracker](https://github.com/Kautiontape/ChatFold/issues).
If folding turns itself off, please include what `/chatfold debug` prints.
