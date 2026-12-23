# BG Optimizer for Mac

A menu-bar app for Apple Silicon Macs. When a background job keeps one of your own processes busy (by default over
50% of a core for one minute), it puts that process in macOS background mode, so it runs at low priority on the
efficiency cores and your foreground work stays smooth. **It never kills anything, and every change is reversible.**

**Game & AI mode**: while one of the apps you chose (a game, LM Studio, the app you chat with a local model in) is in
front, other background jobs are slowed sooner (over 25% of a core for 15 seconds), so it gets more of the Mac. Only apps you
picked count, matched by their code signature: no program can switch it on by calling itself a game or an AI tool.

**What uses the battery** (1.7.0): the Processes tab shows each job's energy in watts, the Battery tab says which apps used
the most energy in each session, and from the same place you can keep an app slow whenever you are not using it, quit it,
or stop it starting by itself. On battery the rule is stricter, and the panel warns when the battery goes down fast.

A slowed process goes back to normal when it comes to the foreground, when it calms down (under a quarter of the
threshold for a minute), when you pick "Give everything back now", when you switch the app off, or when you quit.

Written in Swift (SwiftUI and AppKit) with no third-party code. English and Ukrainian interface.

## Quick start

1. Open the [latest release](https://github.com/Aleks108-heaven/BG-optimizer-for-Mac/releases/latest) and download
   `BG-Optimizer-<version>-arm64.dmg` (Apple Silicon Mac, macOS 13 or newer).
2. **Check that the download really comes from this repository before anything else** (needs the GitHub CLI,
   `brew install gh`), in the folder you downloaded it to:

       gh attestation verify BG-Optimizer-<version>-arm64.dmg --repo Aleks108-heaven/BG-optimizer-for-Mac

   It must end with a success message. If it fails, or you got the file from anywhere else, delete it and stop.
3. Open the `.dmg` and drag *BG Optimizer* onto *Applications*.
4. macOS will refuse the first launch, because the app is not notarized by Apple. Only after step 2 succeeded, run this
   once in Terminal, then open the app:

       xattr -dr com.apple.quarantine "/Applications/BG Optimizer.app"
       open "/Applications/BG Optimizer.app"

   Or try to open it, then use System Settings > Privacy & Security > **Open Anyway**.

   What this does: macOS marks every download "quarantined" and checks it with Gatekeeper on first launch. The command
   removes that mark **from this one app only** (`-r` covers the files inside it, nothing else), so Gatekeeper's
   notarization check is skipped for it; the attestation in step 2 is what replaces that check. Never run it for an
   app you have not verified, and never on a whole folder such as `/Applications` or `~/Downloads`. The safest way of
   all is to build the app yourself (see [Install](#install)): a self-built app is never quarantined.
5. Follow the welcome screen. The app starts switched off; *Observe only* is the safe way to begin.

Details, the checksum check and building it yourself are under [Install](#install).

## Install

**Requirements:** an Apple Silicon Mac (M1 or newer; the app is arm64 only, there is no Intel build) and macOS 13 or
newer. It is built for macOS 13+, but it has been run only on macOS 27 on an M1 MacBook. The GitHub workflow also builds it and
runs the automated tests on the newest Apple Silicon macOS runner GitHub offers (`macos-latest`).

### Option 1: download the installer (built by GitHub)

The workflow in `.github/workflows/build-macos.yml` builds the app on a GitHub-hosted Apple Silicon Mac, runs the
whole automated test suite and a start-up test of the finished app, and keeps the installer. In the repository on
GitHub, either open **Releases** and take the latest `BG-Optimizer-<version>-arm64.dmg` plus `SHA256SUMS.txt`
(a release is created when a tag such as `v1.0.0` is pushed), or open the **Actions** tab, pick the latest successful
run and download the `bg-optimizer-macos-arm64` artifact (it holds the same two files). Check the download against the
checksum file, from the folder that holds both:

    shasum -a 256 -c SHA256SUMS.txt

The checksum only shows that the download is not corrupted, because it comes from the same place as the installer. For
releases built after v1.0.0, GitHub also signs a build record that proves the `.dmg` was built from this repository
by this workflow. Check it before you remove the quarantine flag below (needs the GitHub CLI, `brew install gh`):

    gh attestation verify BG-Optimizer-<version>-arm64.dmg --repo Aleks108-heaven/BG-optimizer-for-Mac

Open the `.dmg` and drag *BG Optimizer* onto *Applications*.

**Opening it the first time.** The app is signed ad hoc (the minimum Apple Silicon needs to run it) but it is not
notarized by Apple, which needs a paid developer account. So macOS says it "could not verify BG Optimizer is free of
malware" and will not open it. That is Gatekeeper reacting to the download flag. Remove the flag once, in Terminal,
then open the app as usual:

    xattr -dr com.apple.quarantine "/Applications/BG Optimizer.app"
    open "/Applications/BG Optimizer.app"

Or, without Terminal: try to open it, then go to System Settings > Privacy & Security, scroll down and press
**Open Anyway** (it asks for your password). On recent macOS versions Control-click > Open no longer gets past this.
Do the same again after installing a newer version. macOS's policy check (`spctl`) rejects this build, as expected for
an app that is not notarized; the first launch on a second Mac has not been tested.

### Option 2: build it yourself (no warning)

An app you build yourself is not quarantined, so macOS does not warn. You need only the Xcode command-line tools, not
full Xcode:

    xcode-select --install                      # once
    git clone https://github.com/Aleks108-heaven/BG-optimizer-for-Mac.git
    cd BG-optimizer-for-Mac/BGOptimizer
    ./build.sh --install                        # builds and copies the app to ~/Applications/BG Optimizer.app
    ./build.sh --dmg                            # also builds dist/BG-Optimizer-<version>-arm64.dmg

Without any warning for other people the app must be signed with an Apple *Developer ID* and notarized by Apple. That
needs a paid Apple Developer Program account; the build script does not do it yet.

### Settings and removal

Settings, the protected list and the Launch at login choice are stored per Mac and are not copied; a new Mac starts
with the welcome screen. To remove the app completely: switch off Launch at login, quit it, delete
`~/Applications/BG Optimizer.app`, and delete `~/Library/Application Support/BGOptimizer`,
`~/Library/Logs/BGOptimizer` and the settings (`defaults delete com.alexxxela.bgoptimizer`).

## Use

A speedometer icon appears in the menu bar. The number next to it is how many processes are slowed.

**Click the icon** to open the panel: the on/off switch, a status line, and each slowed job with its CPU use, how long
ago it was slowed, and a **Restore** button (a job you restore is not slowed again until it calms down or exits).
Below are **Give everything back now**, Settings…, Activity… (⌘Y) and Quit. **Right-click (or control-click)** the
icon for the plain text menu, which also has Launch at login; it is the way in if macOS hides the icon on a crowded
menu bar.

The app starts switched OFF; choices are remembered. Launch at login may need approval in System Settings > Login
Items; keep the app in `~/Applications`, because login items remember the location. Every change to the login setting
is written to the log as `LOGIN`. Command line: `BGOptimizer --login on|off|status`.

**Settings window**

- *General*: on/off switch, launch at login, **Administrator actions** (off again at every start: it is never saved, so
  another program cannot switch it on by editing the preferences), **Observe only** (the log shows what would be slowed; nothing is
  changed, and anything already slowed is given back), how busy (20-95% of one core) and for how long (30 s to 5 min)
  before a job is slowed, and what is slowed right now. Changes apply immediately.
- *Games and local AI*: **Game & AI mode** (the switch is on by default, but it does nothing until you add apps): while one of
  **the apps you chose** with *Choose app…* is in front, every other background job is judged by the stricter rule *over 25%
  of a core for 15 seconds* (or yours, if it is already stricter), and for 20 seconds after. An app is added only if its code
  signature checks out, and it counts only while its running code still matches: signed by the same developer (Team ID), or,
  for a program without a developer ID, exactly the same build (add it again after an update). A look-alike with the same
  name, or the app with its files changed, does not count. Nothing a program says about itself (its name, its App Store
  category) turns the mode on. The panel and the Processes tab say when it is on and why; the log says `BOOST`.
  **Let local AI be slowed in the background** (off by default): local AI hosts are then treated like any other job, slowed
  when they stay busy and are not in front. Cooler and quieter, slower answers; it mostly changes work on the processor, much
  less work on the graphics chip. A few tips on what actually lowers the load of a local model (its size, unloading it, Low
  Power Mode) are listed there too.
- *Protected apps*: apps you never want slowed (type a name or choose an app), on top of the built-ins.
- *On battery* (General tab): **Slow jobs sooner on battery** (on by default): off the charger the rule becomes *over 35% of a
  core for 30 seconds* (or yours, if stricter; Game & AI mode is stricter still); on the charger your rule applies again. Logged
  as `BATTERY`. **Warn when the battery goes down fast** (on by default): when it loses 20% an hour or more over 10 minutes on
  battery (at least 3 points, because the battery shows whole percent), the panel says so and names the three apps that used the
  most energy in the last minutes, with buttons for the Processes tab sorted by energy and for System Settings > Battery (Low
  Power Mode is switched on there, by you; this app never changes it). A macOS notification too, if you allow it. At most every 30
  minutes. Logged as `DRAIN`.
- *Always slowed in the background* (Protected apps tab): apps you added with the **…** button. They are put in background
  mode as soon as they are not in front, busy or not, and get full speed back when you bring them to the front or restore one;
  never while they play sound or are in a call, never a protected program, nothing in Observe only. Taking an app off the list
  gives it back at once.
- *History* (General tab): **Remember which apps were busy** (on by default) keeps, in 10-minute slices, the CPU time of the busiest
  apps and which app was in front, only while the app is switched on, only on this Mac, for 8 days
  (`~/Library/Application Support/BGOptimizer/usage.jsonl`, private to you). It is what the Battery tab shows inside a session.
  Switching it off deletes the file.
- *Language*: **System default, English or Українська** (Ukrainian). It switches at once, with no restart, and is
  remembered. The welcome screen has the same picker. "System default" follows the Mac's language list (the first of
  English or Ukrainian found). The log file and the Log tab stay in English on purpose; dialogs drawn by macOS itself
  (for example the Choose app panel) follow the system language.

**Activity window** (panel > Activity…)

- *Status tiles* about the Mac, refreshed every 5 seconds while the window is open, in one compact row with a thin bar
  each: CPU load, **graphics** (how busy the graphics chip is, read from the I/O Registry like Activity Monitor's GPU History;
  games and local AI mostly load it), memory (pressure level and GB in use), thermal state (whether macOS is throttling the
  chip), battery (charge, time left or to full; Low Power Mode and health in the tooltip and on the Battery tab) and free
  storage. A tile shows a warning symbol and
  wording, not just a color, when something needs attention. Battery health is read from the same source as System
  Information. Free storage counts space macOS can reclaim, like Finder does, so it is a little higher than `df`. In a window at least 520 points tall on the Processes tab the tiles are shown; in a small window and on the other tabs they become a one-line strip with the same readings and warning symbols (details in the tooltip), so the table keeps its room. Each tab's explanation is one line; **More** opens the full text.
- *Processes*: all of the user's own processes (not system or other users'), busiest first, with CPU use, **Memory** (the
  figure Activity Monitor shows, read only; click the header to see which use the most), **Energy** (watts, as macOS counts
  them for each process: mostly processor work, not the screen; the tooltip says how much of its processor time ran on the
  performance cores, so you can see a slowed job move to the efficiency cores) and a status
  chip: Slowed, Watching, Would slow (observe only), Skipped (browsers, calls, media, editors, the app in front: never
  slowed automatically), Protected (system, security, local AI, the protected list: never slowed, even by you) or
  Normal, plus the reason in plain words. Click a column header to sort, filter by name, or hide idle processes. The
  engine builds these rows only while this window is visible.
- *Change a job* (the **…** button at the end of a row opens a native menu at the mouse). Only these reversible
  actions exist:
  - **Slow down now**: puts it in macOS background mode. For browsers, calls, media apps, editors and anything
    keeping the Mac awake there is a warning first (the default button is Cancel).
  - **Restore normal priority** for a job that is slowed.
  - **Never slow “app”**: adds the app (all of its processes) to the protected list. **Remove from the protected
    list** undoes it. If the job was slowed, it goes back to normal at once.
  - **Always slow “app” in the background** / **Stop always slowing it** (see *Always slowed in the background* above).
  - **Quit “app”…**: for an ordinary app only (never anything under /System or /usr, a security tool, or this app), after a
    confirmation (Cancel is the default). It is the same polite quit as ⌘Q, so the app can ask to save; nothing is forced, and
    the app is checked again at the moment you confirm. Logged as `QUIT`. Processes that are not apps have no Quit: slow them.
  - **Does “app” start by itself?**: opens the Startup tab filtered to that app, where its start at login can be switched off.
  - A job that cannot be changed shows why in the menu (for example "System process", "You are using it").

  A job slowed by hand stays slowed until you restore it, bring its app to the front, or it exits (it is not released
  just for being quiet). A banner above the table confirms or explains each action. There is no kill and no way to
  raise priority. Right-clicking a row does not open the menu yet; use the **…** button.
- *Startup*: everything that starts by itself at login or boot, apart from macOS's own items: agents and daemons from
  the user's and the system Library, and apps registered as login items. Each row shows what it is, when it starts
  (at login, kept running, on a schedule, on demand), whether it is running now, and whether it is on. **Every agent of your
  session has a switch** (since 1.8.0): your own (`~/Library/LaunchAgents`) and the system-wide ones apps install for every user
  (`/Library/LaunchAgents`: CCleaner, updaters). Switching one off tells launchd not to start it for you at the next login
  (`launchctl disable gui/<uid>/<label>`): no password, nothing deleted, the file in /Library untouched, and the same switch turns
  it back on. An agent that macOS starts again whenever it is quit (`KeepAlive`) is marked **Restarts itself**; switching one
  off while it runs asks whether to **stop it now** as well (`launchctl bootout`), because otherwise quitting it never sticks.
  If you quit an app from the Processes tab and it comes back by itself within about 20 seconds, the app says which agent
  restarted it and offers to switch that agent off, and the **…** menu of any process an agent keeps alive has **Stop “app”
  from restarting itself…**. Never macOS's own items, security tools (recognised by name **and**, since 1.9.0, by a program signed
  by an identified developer, so a look-alike is not protected), this app, or an agent whose label has unusual characters. Daemons run as root and still need
  Administrator actions; login-item apps show a **Settings…** button that opens System Settings. The list takes a few seconds
  to read and is read only when the tab is opened or Refresh is pressed.
- *Fans*: **read only.** Each fan's speed (rpm), its range, and whether it is in automatic mode ("Not automatic" means
  something other than macOS, such as a fan-control app, has taken it over), and the temperature sensors in groups with the
  hottest reading of each: chip, CPU performance and efficiency cores, GPU, Neural Engine, battery, SSD and others
  (**Show every sensor** lists them all by name). A state is shown with a symbol and a word, not only a colour; the limits
  (chip warm from 85 °C and hot from 100 °C, battery 45 and 55, SSD 70 and 80) are rough guides, because Apple publishes none.
  A Mac without a fan (the MacBook Air) says so. It is read every 5 seconds only while this tab is showing. **The app does not
  set fan speed:** that needs administrator rights (an ordinary program is refused by the system), and this app asks for none
  and installs no helper. macOS runs the fans itself; the Thermal state tile shows when it is actually slowing the chip down.
  The readings come from the SMC and Apple's thermal sensors, which Apple does not document (see `SECURITY-REVIEW.md` S-24).
- *Battery*: **read only.** How fast the battery drains while the Mac is **awake** and while it is **asleep**, from the
  power log macOS keeps itself (`pmset -g log`, about the last week), so it also shows nights from before the tab existed and
  nothing runs in the background to collect it. Two cards give the drain in percentage points per hour and how long a full
  battery would last at that rate; for sleep they also count how often the Mac woke itself for a moment (maintenance and
  push wakes, typically a few seconds each) and how long those add up to. Below them (with the battery's
  health) every session, a stretch awake or asleep, grouped by day: its times, length, what started it (lid opened or closed,
  idle, keyboard), the level at each end and the drain, one compact line each. **Click a session to see what happened in it.**
  Awake: which apps used the most energy (as a share of a full battery), which did the most processor work and which were in front (from the usage record above, so only for time
  when BG Optimizer was on), and what kept the Mac from going to sleep by itself (from macOS's own assertion lines, for
  example *Sound playing (coreaudiod) 1 h 12 min* or *Contacts sync (AddressBookSourceSync) 30 min*). Asleep: how often it
  woke by itself and why (scheduled tasks, maintenance, network or Bluetooth), how long those moments added up to, and for
  which part of macOS (for example *Network discovery (mDNSResponder) ×257*). A name from the power log is shown only if it can be checked now:
  that process is still running, it is the same one, and it is yours or part of macOS. Any other name (the log covers every
  account on this Mac, and a program names itself) is counted as *Other programs (no longer running, so not checked)*. There
  is no chart any more: the sessions say
  the same thing more precisely. Only sessions on battery from start to end are measured (plugged-in
  time is shown but not counted), and a session shorter than 5 minutes is left out. The battery reports whole percent, so a
  change of 1 or 2 points is marked "~" (rough). It is read when the tab is opened or **Refresh** is pressed (about 2 seconds).
  Limits: macOS keeps about a week; plugging in *between* two log lines cannot be seen (only a net rise in charge is, and
  that session is left out); and the format of the log is not documented by Apple, so the parser accepts only lines it fully
  understands (a Mac whose log looks different shows no history).
- *Drivers*: what macOS keeps for third-party hardware and security software: system extensions (`systemextensionsctl
  list`), old kernel extensions in `/Library/Extensions`, and the root helper tools in `/Library/PrivilegedHelperTools`.
  Each row has a status: **Probably not in use** (switched off, and no app from the same maker is installed), **Maker's
  app not found**, Switched off, Waiting (for your approval, or to be removed at the next restart), Old type (a kernel
  extension), Enabled or Installed. **By default it only reads.** Removing a driver needs an administrator (and
  `systemextensionsctl uninstall` needs SIP switched off), so a system extension is left to System Settings (the gear button
  opens it) or the maker's uninstaller. If you switch on **Administrator actions** in Settings (off by default), a helper
  tool or kernel extension marked Probably not in use or Maker's app not found also gets a **Remove** button: you confirm,
  macOS asks for your password (this app never sees it and asks again next time), and the file is **moved, not deleted**, to
  `/Library/BG Optimizer Removed Drivers/<time>` so you can put it back. The same switch lets the Startup tab turn a
  third-party launch daemon off or on. This has not yet been run with a real password (see SECURITY-REVIEW.md S-40). It does not decide that a driver is *out of date*: that needs the maker's list of versions, and
  this app never uses the network, so it shows the version or the date for you to compare. Apple's own items are never
  listed. "Maker's app not found" can be wrong for an app kept in an unusual place; "Enabled" is only a guess about
  *use* for a helper tool, because macOS does not say whether one is used.
- *Storage*, **Safe cleanup…**: the kinds of item apps make again by themselves, to the Trash in one go: log files and Xcode
  build files (ticked) and app caches (offered, not ticked: an app rebuilds its cache, which costs time and energy the next time it
  starts). Never possible leftovers (a guess, so one by one), nothing in use by a running app, nothing under 1 MB; each item still
  passes every rule of Move to Trash when it is moved, and the result is one summary. It frees disk space only: it does not make
  the Mac faster or the battery last longer, which is why there is no automatic cleaning.
- *Storage*: what is taking space in **your own Library**: app caches, app logs, Xcode build files, and **possible
  leftovers** of apps you removed (settings, containers and caches whose maker has no app installed or running; for
  example what ESET or Malwarebytes leave behind). It is read only until you act: each row has **Reveal in Finder** and
  **Move to Trash…** (a confirmation first, Cancel is the default). Nothing is deleted and nothing is cleaned
  automatically; the Trash keeps the item until you empty it, so it can be put back. It is refused while Observe only is
  on, for an item used by a running app, for macOS's own items (`com.apple.`), this app's own files, an installed
  security tool's caches and logs, symbolic links, and anything outside the listed folders. Only direct children of
  `~/Library/Caches`, `Logs`, `Developer/Xcode/DerivedData`, `Application Support`, `Preferences`, `Saved Application State`,
  `HTTPStorages`, `Application Scripts`, `Containers` and `Group Containers` are ever looked at; `/Library` and system
  extensions are never touched (to remove those, use the vendor's uninstaller). "Possible leftover" is a guess from
  the name (a `com.`/`org.`/`net.` identifier whose maker has no installed app), so read the row before you move it. The
  size of another app's container is not read (macOS keeps it closed), and macOS may refuse to move one; do that in Finder.
- *Security* (1.9.0, **read only**): **macOS protections**: Gatekeeper, System Integrity Protection, FileVault, the firewall
  (and stealth mode), XProtect (its malware definitions' version and date; flagged if older than 60 days) and automatic security
  updates, each with a line saying what it does and, if it is off, a button to the right System Settings page. **Apps and
  startup programs**: who signed each app in /Applications and ~/Applications, each startup agent's and daemon's program and each
  root helper tool: Apple, App Store, Developer ID (with the Team ID), no developer ID, not signed, changed after signing, or a
  **look-alike security tool** (named like one, not signed like one). By default only the ones worth a look are listed. A
  signature says who made a program and that it was not changed since; it does not prove it is harmless. **Network**: what each
  program has received and sent since it started (`nettop`, every process), and for your own programs the addresses they talk to
  and the ports they accept connections on (`lsof`). Nothing here changes a setting, and nothing leaves the Mac. Blocking
  connections needs a network filter from an identified developer; LuLu (free, open source) does that. Read when the tab is
  opened or Refresh is pressed (a few seconds).
- *Log*: the recent activity log, with **Clear log…** (asks first). The full log is
  `~/Library/Logs/BGOptimizer/actions.log` (rolls over at 1 MB).

**First launch.** On the very first start (no saved choice yet) a welcome window explains the safety rules and asks how
to start: *Observe only* (recommended) or *Start optimizing now*, plus Open at login, which is off unless ticked.
Nothing is applied until Get started is pressed; closing the window leaves everything off. `--first-run` shows it again.

**Dock and menus.** While an Activity, Settings or welcome window is open the app has a Dock icon and a normal menu
bar (⌘C ⌘V ⌘W ⌘M ⌘Q work, a minimized window shows the app icon); with no window open it is menu-bar-only again. The
Activity window stops refreshing while it is minimized, covered or closed, and can be made small (about 600 x 440).

## Safety

- Software priority only. It cannot damage the hardware; heat and power stay under the chip's own control.
- Only the user's own processes. Root and other users' processes are unreadable and never touched.
- Game & AI mode never loosens your rule and never slows the app that turned it on; it only judges the other background
  jobs sooner, and only an app you chose, with a matching code signature, in front, can turn it on.
- The test hooks `BGOPT_LOG_DIR` and `BGOPT_STATE_DIR` work only in the test copies (another bundle identifier); the real
  app ignores them.
- Never touched, no override: the frontmost app and everything inside it, Finder/Dock/WindowServer and other system
  parts, anything under /System or /usr (except Spotlight and Photos analysis workers), security tools, local AI hosts
  (Ollama, LM Studio, llama.cpp, ...; unless you switch on "Let local AI be slowed in the background"), the app itself, and
  the protected list.
- Reported in the log but not slowed automatically: browsers, calls, music/video, audio apps (any name with "audio" or
  "sound"), code editors, terminals.
- Anything holding a "keep the Mac awake" assertion (playback, calls, downloads) is left alone.
- Before each change it re-checks that the process is still the same one (PID plus start time).
- Quitting, SIGTERM and turning the switch off all release everything first. If the app is killed hard, the next
  launch releases whatever it had slowed (`~/Library/Application Support/BGOptimizer/slowed.json`).
- Only one copy runs at a time. The log and state files are private to the user (700/600).
- **When a job is changed by hand**, the engine decides again, whatever the window showed: system, security, local AI,
  protected and in-front jobs are refused; browsers, calls, media, editors and anything keeping the Mac awake need
  confirmation; the job must still be the same process; it is refused while the app is switched off or in Observe only.
  Every action and every refusal is written to the log.

- **Storage is the one place that removes files from where they were**, and only into the Trash, one item at a time, after
  you confirm. See the *Storage* bullet above for what is refused; the rules are checked again at the moment you press
  the button, not only when the list was drawn.

See `SECURITY-REVIEW.md` for the attack surface, findings and performance measurements.

## Automated checks

    ./BGOptimizer/tests/run.sh

Checks the translations, the log (private permissions, one line per entry, clear), the row menu, the Storage rules (what is
offered, what is never offered, every refusal for Move to Trash, in a stand-in home folder), startup items
(parsing, the rules for changing, a real read), the security-tool name rule (a name must start a word), the Drivers tab
(reading `systemextensionsctl list`, the decision for every kind of row, stand-in folders, a real read), the Battery tab's
log parser (sleeps, wakes, their causes and the assertion lines), sessions, what happened inside them and the drain figures (hostile and 17 MB input, and this Mac's real log counted a second way), the usage record (privacy, slices, damaged lines,
pruning, clearing, in a stand-in folder), Game & AI mode's rules (games, local AI hosts, the stricter rule), the Fans tab's
decoding and grouping (the real sensor names of an M1 MacBook Pro, impossible readings refused, no memory growth over 300 reads, a real read that also passes on a Mac without fans), the rules for changing jobs by hand (with harmless sleeper processes;
a system process of the current user is used only to confirm it is refused), and a start-up test of the finished app
(windows, Dock icon, minimize and restore). About a minute. On a machine without a Finder, a per-user launchd domain or
a window server, the parts that need them are skipped with a message. Every section has a time limit, and on GitHub
Actions each section's result is also copied into an annotation on the run page. Outside programs the app runs
(`launchctl`, `sfltool`, `system_profiler`, `systemextensionsctl`) are stopped after a time limit instead of being waited for forever.

## Development

Dev aids: `BGOptimizer --headless [--dry-run] [--threshold N] [--sustain N] [--interval S] [--seconds N]` runs the
engine without the UI. `--snapshot-panel <prefix>` and `--snapshot-windows <prefix>` draw the windows to PNG files
without starting an engine (add `--lang en` or `--lang uk`). `--selftest-window` opens the Activity window, minimizes,
restores and closes it, and logs what the app did. The environment variable `BGOPT_LOG_DIR` moves the log folder
(used by the tests).

**Translations** are in `BGOptimizer/Resources/en.lproj/App.strings` and `uk.lproj/App.strings` (the key is the English
text; Ukrainian plural forms are `.one`, `.few`, `.many`). To add a language, copy `uk.lproj`, translate it, add it to
`AppLanguage` and the Language picker, and list it in `Info.plist`. `python3 BGOptimizer/tools/check_strings.py` checks
that nothing is missing, placeholders match and nothing is stale; `build.sh` runs it first and stops if it fails.

Design notes and the reasoning behind decisions are in `DESIGN.md`. The QA notes at the top level (`macos.md`,
`security-checklist.md`, `web-qa-checklists.md`, `qa-reviewer.md` and others) are the checklists used for the review.
`bgcalm.py` is the earlier Python command-line prototype (`python3 bgcalm.py --apply`); the app replaces it.

## Status and limits

Tested on an M1 MacBook (16 GB) running macOS 27 with CPU-burner scripts, harmless sleeper processes and the real
system. Verified there (the 625 automated checks plus manual checks):

- slowing (scheduler priority 31 to 4), release on calm-down, on quit and on SIGTERM, recovery after `kill -9`,
  single instance, protection lists including user-added names;
- per-job Restore sticks (not slowed again over the next 15 s); Observe only leaves a busy job untouched;
- the Activity rows against real processes (Watching, then Slowed; a browser shows Skipped; the app in front is never
  touched) and the system readings against `pmset`, `sysctl`, `vm_stat` and System Information;
- changing jobs by hand: slowed and restored with the priority read back with `ps`; a system process refused and
  unchanged; a wrong identity refused; a browser-like job refused without confirmation and slowed with it; a manual
  slow-down not released for being quiet; protecting an app released it and blocked further slow-downs;
- startup items: a real switch off and on with the result read back from launchd; macOS items, security tools, this
  app, mismatched or out-of-folder files, path tricks, odd labels and symbolic-link escapes are refused;
- Ukrainian plural forms (1, 2, 4, 5, 11, 12, 14, 21, 22, 25, 101), positional arguments, decimal comma and the
  fallback to English; settings saved by an older version still load; every screen drawn to images in both languages
  and both appearances;
- the finished app opened its windows, minimized, restored and closed them without crashing, with the Dock icon and
  background work behaving as described above;
- the menu-bar panel's accent-colored switch and a popup menu opening at the mouse were confirmed in the running app
  by a user.

Not tested by hand: the Drivers tab clicked in the real app (sorting, the filter, Open Login Items settings), reading kernel
extensions from a real `/Library/Extensions` (the development Mac has none; the logic is tested on stand-in folders), the Storage tab clicked in the real app (Reveal in Finder, the confirmation, Move to Trash; the rules behind
them are tested), moving another app's container to the Trash (macOS may ask or refuse), the final right-aligned placement of the row menu (an earlier placement was confirmed), the confirmation dialog and the banner in the real window, column sorting, Hide idle processes,
the Language picker clicked in the real app, the welcome window's Get started button, the panel's Restore button in
the real app (only the engine call behind it), turning Launch at login on from this version, release when a slowed
app is brought to the foreground, a Mac without a battery (the battery tile is hidden there), any chip other than the
M1, any macOS other than 27, and a second Mac (the GitHub workflow builds and tests the app on GitHub's newest macOS runner, but nobody has yet opened the
downloaded installer by hand on another Mac).

The Ukrainian text was written with AI assistance and has had only partial review by a native speaker; corrections are
welcome (edit `uk.lproj/App.strings` and run the translation checker).

## License

MIT. See `LICENSE`.
