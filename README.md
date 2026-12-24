# Chat Fold

Chat Fold takes your chat messages as they come in and tucks the older ones into little collapsed pockets. If you keep everything in one chat window, it can definitely - in a word - get very freaking spammy. Whispers and party chat get buried under friends logging in, addons spewing status updates, reputation from each Bloodsail kill, dice rolls, and (for the brave ones) General chat.

Chat Fold puts the 95% of messages you don't need under a single line, so the ones you do want stay on screen longer.

![Chat with a fold closed, and the same fold clicked open](media/1beforeafter.png)

## How It Works

When a bunch of these arrive in a row, the newest few stay visible (three by default) and the older ones fold into one line:

    12:01 [Guild] Tia: anyone for Deadmines?
       » See 14 Addon, System and Progress messages
    12:03 Discovered Sen'jin Village: 5 experience gained
    12:03 Bob has come online.
    12:04 Loadout Manager: switched to Fishing

- Click the line to read what's inside. Long folds have `[Earlier]` and `[Later]` links, and `« Hide` closes it again.
- As more spam comes in, it joins the fold above it.
- You pick which kinds of message fold, so it won't hide things you actually *do* want to see. With the defaults, guild, party, whispers and say always stay on screen.

## Settings

Type `/chatfold`, or click Chat Fold in the addon list on the minimap.

![The settings window](media/4settings.png)

- Turn folding on and off.
- Set how many of the newest lines stay visible (1 to 20) and how many lines an open fold shows at a time (4 to 40).
- Click **Fold now** to fold everything in every chat window right away, including the newest lines.
- Pick what folds:

| Kind | Covers | Folds by default |
|---|---|---|
| System | notices, friends logging in and out, channel joins | yes |
| Addon | lines printed by addons | yes |
| Progress | experience, honor, reputation, skill | yes |
| Loot | loot, money, currency | yes |
| Achievement | achievements | no |
| NPC | NPC speech | no |
| Channel | General, Trade and other channels | no |
| Say | say, yell, emotes | no |
| Whisper | whispers | no |
| Party | party chat | no |
| Raid | raid chat and raid warnings | no |
| Instance | instance chat | no |
| Guild | guild and officer chat | no |
| Other | anything else | no |

Slash commands do the same: `/chatfold on`, `off`, `now`, `keep 5`, `page 20`, `guild` (or any other kind, to switch it), and `status` to list them all.

## Notes and Limitations

- It never clears your chat window. If something doesn't look right, it stops folding until you `/reload`, so at worst you see more messages.
- It doesn't fold while you're scrolled up. It catches up when you're back at the bottom.
- A chat window created after login needs a `/reload` before it folds. Folds don't carry over a `/reload`.
- It leaves the combat log alone.
- In instances, Blizzard hides some chat lines from addons, and those can't be folded.
- Works with Blizzard's chat and [EllesmereUI](https://github.com/EllesmereGaming/EllesmereUI)'s. Addons that draw their own chat window may not work.
- Forever only.

## Installation

1. Download `ChatFold-<version>-forever.zip` from the [latest release](https://github.com/Kautiontape/ChatFold/releases/latest).
2. Unzip it into `World of Warcraft/_forever_/Interface/AddOns/`. You should end up with a `ChatFold` folder in there.
3. Restart the game.

With WowUp, choose **Install from URL** under **Get Addons** and paste `https://github.com/Kautiontape/ChatFold`.

## Feedback

Bug reports and requests go in the [issue tracker](https://github.com/Kautiontape/ChatFold/issues). If folding turns itself off, include what `/chatfold debug` prints.
