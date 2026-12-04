<p align="center">
  <img src="assets/TV-Channel-Guide.png" alt="TV Channel Guide icon" width="128">
</p>

# TV Channel Guide

Free UK TV listings for Freeview, Freesat and Sky channels: a channel grid, what's on now and next, search, favourites, reminders and printing.

![Version](https://img.shields.io/badge/version-v1.01-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/TV-Channel-Guide)

## ✨ Features

TV Channel Guide is a PowerShell/WPF tool that shows a week of UK TV listings on your PC, free and without an account: the Freeview and Freesat channels, plus any Sky channels you choose.

- **Channel grid**: channels down the side, times across the top, with a line for now. Drag or scroll to move about, zoom in and out, and jump to any of the next seven days or a time of day.
- **Now and next**: what's on every channel right now, how long it has left, and what's on after.
- **Search** for a programme across the whole week, by title or (if you tick it) by what it's about too, with **Clear**.
- **Programme details**: times, series and episode, new, rating, subtitles, the description, and a picture for Sky programmes. **Other showings** finds it again later in the week.
- **Freeview or Sky**: the first time it starts, the guide asks how you watch. On **Freeview** (or Freesat) the channels come in Freeview's order with Freeview's numbers (BBC One 1, BBC Two 2, ITV1 3 ...); on **Sky** they come in Sky's order and numbers (101, 102 ...) and Sky's own channels can be added too. The **Your TV** button at the top swaps between them any time.
- **Your region**: it asks for your TV region (one of 20) at the same time, and **Your TV** changes it too. Then the guide shows your local BBC One, ITV1 (STV in Scotland, UTV in Northern Ireland) and Channel 4, plus S4C and BBC Two Wales in Wales, and BBC Scotland and BBC ALBA in Scotland, in the usual places at the top. London's are shown until you choose.
- **Your channels**: tick the ones you want in the **Channels** window and drop the rest. **Show** narrows the guide to films, sport, news, kids and more.
- **Favourites**: star a channel and it comes first; **Show > Favourites** lists only them.
- **Reminders**: for one showing or every showing of a programme. A small window pops up a few minutes before it starts (you choose how many) while the guide is open, even minimised.
- **Printing**: a day's listings for your favourites or all your channels from any time, printed or saved as a web page.
- **Sky channels** (when you watch on Sky): about 150 Sky channels that aren't on Freeview or Freesat. Only the ones you tick are fetched.
- Works offline with what it already has, refreshes itself every eight hours, and remembers the window's size and place; light and dark looks (or follow Windows), Help and an About box.

## 🖼️ Screenshots

![TV Channel Guide main window](docs/screenshots/main-window.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- An internet connection to download the listings (about 20 MB, at most every eight hours).

## 📦 Installation

1. Download `TV-Channel-Guide-v1.01.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **TV Channel Guide.cmd** in the unzipped folder. It makes a **TV Channel Guide** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start TV Channel Guide.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\TV Channel Guide v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\TV Channel Guide.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start TV Channel Guide (the shortcut, the Start menu, or **TV Channel Guide.cmd**). The first start downloads the listings, which takes a few seconds, then asks whether you watch on Freeview or Sky, and your TV region.
2. Press **Channels...** to tick the channels you watch, add any Sky channels, and star your favourites.
3. Use the **Guide** tab to browse: the day buttons, **Now**, **Time** and the zoom buttons move you about. Click a programme to see its details on the right.
4. **Remind me...** on a programme pops up a reminder before it starts, for that showing or every showing. The **Reminders** tab lists them, each with **Remove**.
5. **Now and next** shows what's on at a glance; type in **Find a programme** to search the week.
6. **Print...** prints a day's listings or saves them as a web page.

Keys: **Ctrl+F** find, **Ctrl+P** print, **F5** refresh, **Home** back to now, **Esc** clears the search, **F1** help.

## ⚙️ Configuration

**Where settings live:** everything TV Channel Guide stores is in `%APPDATA%\TV Channel Guide\`. It stays on your PC and is never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch it.

- `settings.json`: your channels, favourites, the window, the look and the view.
- `reminders.json`: your reminders, and the ones that have already popped up.
- `Listings\`: the downloaded listings, kept so the guide opens straight away and works offline. Sky days older than two days are tidied away.
- `Logos\`: channel logos.
- `TV Channel Guide.log`: downloads, reminders and anything that went wrong.

**Where the listings come from:**

- Freeview and Freesat: the free [Freeview-EPG](https://github.com/dp247/Freeview-EPG) project, an XMLTV file rebuilt three times a day.
- Sky channels (only when you watch on Sky): the TV guide on Sky's own website. It isn't an official feed, so it could stop working one day; if it does, the guide says so and carries on with everything else.

Listings belong to the broadcasters and are for personal use. No API keys or accounts are needed.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
