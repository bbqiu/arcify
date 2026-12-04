# Arcify

Arc-style tools for Google Chrome on macOS, as a small native menu bar app. No Chrome extension needed. It talks to Chrome through Chrome's AppleScript interface.

![Arcify Settings](docs/general.png)

## Features

- **Tab switcher.** Hold ⌃ and tap Tab to step through recent tabs in a clean list (favicon, title, domain). Release to switch. A quick tap flips to your last tab, and ⌃⇧Tab goes backward. It shows the current Chrome profile's tabs only, and a tab you just opened (like a ⌘-click) comes right after the current one.
- **Duplicate tabs.** When a new tab opens a URL that's already open in the same profile, Arcify shows the existing tab and closes the new one. The URL must match exactly. Tabs you duplicate on purpose with Chrome's Duplicate command are kept.
- **Link routing.** Set Arcify as your default browser, and links from other apps open in the Chrome profile you choose, using rules like `github.com/myorg` or `*.example.com`. If that exact URL is already open in the profile, Arcify switches to that tab.
- **Copy URL.** ⌘⇧C copies the current tab's URL and shows a small confirmation.
- **Pull requests.** An optional menu bar list of "My PRs" and "Needs review", using the GitHub CLI's login (`gh auth login`).

You can turn each feature on or off and change its shortcut under **Settings** (the ▤ menu bar icon → Settings…).

## Install

Paste this into Terminal:

```sh
git clone https://github.com/bbqiu/arcify.git ~/arcify && ~/arcify/install.sh
```

That's it. It builds Arcify, installs it to `~/Applications`, starts it, and opens Settings.

You need an Apple silicon Mac on macOS 14 or later. If Apple's command line tools are missing, the script starts their installer; run the same command again once it finishes.

### Start using it

1. **Pick features.** The Settings window opens on first launch. Everything is on by default. Later, reopen it from the ▤ menu bar icon → **Settings…**.
2. **Allow Chrome control.** In Chrome, press **⌃Tab**. macOS asks whether Arcify can control Google Chrome; click **Allow**.
3. **Set up link routing (optional).** In Settings → General, click **Make Default…**. Then add rules under **Link Routing**, such as `github.com/my-company-*` → your Work profile. Arcify starts with no rules, so every link opens in your default profile until you add some.
4. **Show pull requests (optional).** Run `gh auth login` once and they appear in the ▤ menu.

### Update

```sh
~/arcify/install.sh
```

### Uninstall

```sh
pkill -x Arcify; rm -rf ~/Applications/Arcify.app ~/arcify ~/Library/Application\ Support/Arcify ~/Library/Logs/Arcify.log
```

If Arcify was your default browser, pick Chrome again in System Settings → Desktop & Dock → Default web browser.

## Screenshots

| Link Routing | Pull Requests |
|---|---|
| ![Link Routing](docs/routing.png) | ![Pull Requests](docs/pull-requests.png) |

## Notes

- The build is signed only locally, so each update asks once more for permission to control Chrome.
- Settings are saved to `~/Library/Application Support/Arcify/settings.json`, and logs go to `~/Library/Logs/Arcify.log`.
- Nothing leaves your Mac. The PR list calls GitHub through your own `gh` login, read-only.
