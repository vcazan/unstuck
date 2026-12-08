<p align="center">
  <img src="site/images/icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Unstuck</h1>

<p align="center">
  A free menu bar app that quits stuck apps on your Mac, asks before touching anything that matters, and explains slowdowns.
</p>

<p align="center">
  <a href="https://github.com/vcazan/unstuck/releases/latest/download/Unstuck.zip"><b>Download</b></a>
  &nbsp;·&nbsp;
  <a href="https://vcazan.github.io/unstuck/">Website</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="site/images/panel-busy-dark.png">
    <img src="site/images/panel-busy-light.png" width="356" alt="The Unstuck panel. Something in Safari is hogging the CPU, with buttons to end that process or leave it.">
  </picture>
</p>

## What it does

Every 15 seconds Unstuck checks how hard each of your apps is working. When one has kept a CPU core maxed out for 20 minutes straight, it steps in:

- **Simple apps quit on their own.** Apple apps that save as you go, like Preview, TextEdit, Notes, Calendar or Activity Monitor, get a normal quit, and only while they're in the background. If one ignores the quit, Unstuck offers to force it.
- **Everything else asks first.** You get a notification and a card in the menu bar panel with **Quit** and **Leave it**. Leave it means it won't ask about that app again for a day.
- **Stuck helpers end alone.** When only a helper inside an app is stuck, like a single browser tab's process, it offers to end just that process and leaves the app running.
- **Launch loops get caught.** A script that keeps relaunching the same tool shows up with its command line and what it's costing you.
- **Normal slowdowns get named.** Spotlight indexing, Time Machine backups, Photos analysis, macOS update prep, low memory (with the three apps using the most), heat, and DisplayLink monitors that stutter when the Mac is busy.

It never quits or bothers you about Xcode, VS Code, Cursor, Terminal, iTerm2, Ghostty, Warp, Docker, JetBrains IDEs, Finder, or the parts of macOS you rely on.

## Install

1. [Download Unstuck](https://github.com/vcazan/unstuck/releases/latest/download/Unstuck.zip) and open the zip.
2. Drag **Unstuck** into your Applications folder, then open it.
3. Unstuck isn't notarized by Apple yet, so macOS blocks the first launch. Click **Done**, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

It moves into your menu bar and starts at every login from then on. To update, replace the app in Applications with the new one and open it again.

Unstuck runs on macOS 14 or later, on Apple silicon and Intel Macs.

### Uninstall

This stops Unstuck, removes its login item and deletes the app:

```sh
launchctl bootout gui/$(id -u)/com.vcazan.unstuck
rm ~/Library/LaunchAgents/com.vcazan.unstuck.plist
rm -rf /Applications/Unstuck.app
```

Its history stays in `~/Library/Application Support/Unstuck` until you delete that folder too.

## Privacy

Unstuck has no network code, no analytics and no account. It reads process stats with `ps` and asks macOS about memory and heat. What it handled is kept in `~/Library/Application Support/Unstuck/history.jsonl`, and it logs to `~/Library/Logs/Unstuck.log`.

## Build from source

You need Xcode 26 or later.

```sh
git clone https://github.com/vcazan/unstuck.git
cd unstuck && scripts/install.sh
```

That builds a release copy, installs it to `~/Applications` and starts it. `scripts/install.sh --uninstall` stops it and removes it again.

### How it runs

Opening the app by hand writes a per-user launch agent (`~/Library/LaunchAgents/com.vcazan.unstuck.plist`), hands over to it and quits. launchd then starts Unstuck at login and restarts it if it crashes. Opening the app while it's running shows the panel, or restarts into the new copy if you've replaced it with a newer one.

### Useful commands

| Command | What it does |
| --- | --- |
| `swift run Unstuck --report 30` | Watches for 30 seconds and prints the busiest processes and any launch loops |
| `swift run Unstuck` | Runs in place without the launch agent or notifications, for development |
| `scripts/panel-test.sh` | Opens the real panel from a throwaway copy and checks that it fits its content |
| `swift run Unstuck --screenshots out` | Renders light and dark PNGs of the panel's sample states, like the ones in `site/images` |
| `scripts/package.sh 1.2.0` | Builds a universal `dist/Unstuck.zip` for a release |

These environment variables are read at launch and are handy with `swift run`:

| Variable | Default | Meaning |
| --- | --- | --- |
| `UNSTUCK_STUCK_MINUTES` | `20` | How long an app has to max out a core before it counts as stuck |
| `UNSTUCK_SAMPLE_SECONDS` | `15` | How often it checks |
| `UNSTUCK_EXTRA_SIMPLE_APPS` | none | Comma-separated bundle IDs to treat as safe to quit |

### Releases

Pushing a tag like `v1.2.0` builds the universal app on GitHub Actions and attaches `Unstuck.zip` to a new release. Without signing secrets the app is ad-hoc signed, which is why the first launch needs Open Anyway. To sign and notarize locally, set `UNSTUCK_SIGN_IDENTITY` to a Developer ID Application identity and `UNSTUCK_NOTARY_PROFILE` to a `notarytool store-credentials` profile before running `scripts/package.sh`.

The website in `site/` is plain HTML, CSS and JavaScript, deployed to GitHub Pages on every push to `main` that changes it.

## Credits

The website uses the [Geist](https://vercel.com/font) typefaces (SIL Open Font License), [Phosphor](https://phosphoricons.com) icons (MIT) and [torph](https://torph.lochie.me) for text transitions (MIT). Their licenses are in `site/fonts` and `site/vendor`.

## License

[MIT](LICENSE)
