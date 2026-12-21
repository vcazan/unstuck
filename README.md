<p align="center">
  <img src="site/images/icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Unstuck</h1>

<p align="center">
  A free menu bar app that quits stuck apps on your Mac, catches forgotten dev servers eating memory, asks before touching anything that matters, and explains slowdowns.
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

Every 15 seconds Unstuck checks how hard each of your apps is working and where your memory went. When something has kept a CPU core maxed out for 20 minutes straight, it steps in:

- **Simple apps quit on their own.** Apple apps that save as you go, like Preview, TextEdit, Notes, Calendar or Activity Monitor, get a normal quit, and only while they're in the background. If one ignores the quit, Unstuck offers to force it.
- **Everything else asks first.** You get a notification and a card in the menu bar panel with **Quit** and **Leave it**. Leave it means it won't ask about that app again for a day.
- **Stuck helpers end alone.** When only a helper inside an app is stuck, like a single browser tab's process, it offers to end just that process and leaves the app running.
- **Stuck containers get named.** Docker runs every container inside one virtual machine, so from the outside a stuck container just looks like Docker being busy. Unstuck asks Docker which one it is, and offers to restart just that container. Its data stays.
- **Stuck macOS services restart on their own.** Background services that macOS starts straight back up, like the notifications service (`usernoted`), get restarted and you get told. If one keeps getting stuck, Unstuck stops after two tries and says so.
- **Launch loops get caught.** A script that keeps relaunching the same tool shows up with its command line and what it's costing you.

Memory gets the same care. A Mac runs out of it in swap and disk space while its "free" figure can still look fine, so that's what Unstuck watches:

- **Idle dev servers get flagged.** A Next.js, Vite or other Node dev server that has sat idle for an hour holding 4 GB or more gets a card saying which project it's for, which port it serves and where it was started, with **Stop** and **Leave it**. Stop ends the server and the npm or pnpm that launched it. Servers kept running by a script or launchd, language servers and anything inside an app are left alone.
- **Cursor tabs on stopped dev servers get unloaded.** Cursor's built-in browser keeps a tab's page in memory after its localhost server is gone. Once a tab has pointed at a stopped server for about 10 minutes, Unstuck points it at a blank page. The tab stays open. This works when Cursor runs with a debugging port (started with `--remote-debugging-port=9222`, say).
- **Tight memory gets explained.** When swap fills up, or the disk runs low while swapping, the panel shows swap instead of free memory and names the biggest users by what they really hold, swap included.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="site/images/panel-memory-dark.png">
    <img src="site/images/panel-memory-light.png" width="356" alt="The Unstuck panel with memory tight. A Next.js dev server for storefront is sitting on 33 GB, with buttons to stop it or leave it. Below, Unstuck has unloaded 6 Cursor tabs and restarted the notifications service on its own.">
  </picture>
</p>

It also names normal slowdowns: Spotlight indexing, Time Machine backups, Photos analysis, macOS update prep, Docker building images, heat, and DisplayLink monitors that stutter when the Mac is busy.

It never quits Xcode, VS Code, Cursor, Terminal, iTerm2, Ghostty, Warp, Docker, virtual machines, JetBrains IDEs, Finder, or the parts of macOS you rely on. The closest it comes is unloading a Cursor tab whose server is gone, and asking before it restarts a single container.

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

Unstuck sends nothing anywhere: no analytics, no account, no update checks. It reads process stats with `ps` and asks macOS about memory and heat. The only connections it makes stay on your Mac. While Docker is busy it asks Docker's command-line tool about your containers, and it reads a busy container's recent log only to count lines with errors, never keeping or showing them. It also talks to Cursor's local debugging port to find and unload tabs. What it handled is kept in `~/Library/Application Support/Unstuck/history.jsonl`, and it logs to `~/Library/Logs/Unstuck.log`.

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
| `swift run Unstuck --report 30` | Watches for 30 seconds and prints the busiest processes, launch loops, memory, idle dev servers, Docker containers and Cursor tabs on stopped servers. It only looks |
| `swift run Unstuck --unload-dead-tabs` | Unloads Cursor tabs whose localhost server has stopped, right away. Pass a port to use another Chromium app's debugging port |
| `swift run Unstuck` | Runs in place without the launch agent or notifications, for development |
| `scripts/panel-test.sh` | Opens the real panel from a throwaway copy and checks that it fits its content |
| `swift run Unstuck --screenshots out` | Renders light and dark PNGs of the panel's sample states, like the ones in `site/images` |
| `scripts/package.sh 1.2.0` | Builds a universal `dist/Unstuck.zip` for a release |

These environment variables are read at launch and are handy with `swift run`:

| Variable | Default | Meaning |
| --- | --- | --- |
| `UNSTUCK_STUCK_MINUTES` | `20` | How long an app, service or container has to max out a core before it counts as stuck |
| `UNSTUCK_SAMPLE_SECONDS` | `15` | How often it checks |
| `UNSTUCK_IDLE_MINUTES` | `60` | How long a dev server has to sit idle before it asks about it |
| `UNSTUCK_IDLE_GB` | `4` | How much memory an idle dev server has to hold before it counts |
| `UNSTUCK_EXTRA_SIMPLE_APPS` | none | Comma-separated bundle IDs to treat as safe to quit |

### Releases

Pushing a tag like `v1.2.0` builds the universal app on GitHub Actions and attaches `Unstuck.zip` to a new release. Without signing secrets the app is ad-hoc signed, which is why the first launch needs Open Anyway. To sign and notarize locally, set `UNSTUCK_SIGN_IDENTITY` to a Developer ID Application identity and `UNSTUCK_NOTARY_PROFILE` to a `notarytool store-credentials` profile before running `scripts/package.sh`.

The website in `site/` is plain HTML, CSS and JavaScript, deployed to GitHub Pages on every push to `main` that changes it.

## Credits

The website uses the [Geist](https://vercel.com/font) typefaces (SIL Open Font License), [Phosphor](https://phosphoricons.com) icons (MIT) and [torph](https://torph.lochie.me) for text transitions (MIT). Their licenses are in `site/fonts` and `site/vendor`.

## License

[MIT](LICENSE)
