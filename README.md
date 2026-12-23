# chezmoi

[chezmoi](https://www.chezmoi.io/) in the Omarchy bar: see how the config repository, its remote and your files stand to each other, and bring them together one step at a time.

- `Panel.qml` is the bar widget, an Omarchy shell plugin that runs the helper and draws what it reports.
- `bin/chezmoi-sync` is the helper, a Python script (standard library only) that runs `chezmoi` and `git`. Nothing needs building.

It needs `chezmoi` set up with a git repository (`chezmoi init <url>`).

## What happens by itself, and what does not

Only checking happens by itself. The panel runs `git fetch` in the chezmoi repository when the shell starts, every 30 minutes, and when you open it, and reads `chezmoi status` and `git status`. None of that changes a file, here or on the remote.

Everything else waits for its own button, and no button does another's work:

| Button | Does | Does not |
|---|---|---|
| Pull | `git pull --rebase` in the repository | apply anything to your files |
| Apply | writes the repository's version over one file | touch other files |
| Re-add | copies one file into the repository | commit |
| Commit | commits the repository's changes with your message | push |
| Push | `git push` | anything else |

A red dot on the bar icon means something is not the same everywhere: commits to pull or push, uncommitted changes in the repository, or files that differ from it.

To change how often it fetches, set `fetchMinutes` near the top of `Panel.qml`; `0` turns the background fetch off.

## Using it

Click the icon in the bar. Right-click checks the remote without opening the panel.

- **Remote** shows the branch, how many commits there are to pull and push, and the pull and push buttons. Pull is off while the repository has uncommitted changes: commit them first.
- **Repository** appears when the repository has uncommitted changes (after a re-add, say), with a field for the commit message.
- **Files** lists the managed files that differ from the repository, and which side moved:
  - *Edited here*: re-add puts your edit into the repository.
  - *Newer in the repository*: apply brings it here.
  - *Changed on both sides*: merge opens `chezmoi merge` in a terminal. Apply and re-add still work, but each would discard one side, so they take a second click.

  Click a file to see its diff.

When a pull's rebase stops on a conflict, the panel says so and offers a terminal in the repository, help from an AI, or aborting the rebase (which goes back to before the pull).

| Key | Does |
|-----|------|
| Up / Down | Move through the files |
| Enter | Show or hide the diff |
| `a` | Apply the file under the cursor |
| `e` | Re-add the file under the cursor |
| `m` | Merge the file under the cursor (when both sides changed) |
| `h` | Ask AI for help |
| `r` | Check the remote and the files |

From a keybinding or script: `omarchy-shell chezmoi toggle`, `omarchy-shell chezmoi refresh`.

## Ask AI

Opens your default coding agent (`omarchy default agent`) in a terminal, in the chezmoi repository, with a first message that describes the current state and asks it to explain and propose before changing anything. Claude Code, Codex and OpenCode are started in their ordinary mode, which asks before each change; for any other agent the message is put on the clipboard and a terminal opens in the repository.

`bin/chezmoi-sync prompt` prints that message without starting anything.

## Tests

```bash
python3 -I tests/test_sync.py
```

They run the helper against a throwaway chezmoi source, home and remote in a temporary folder.
