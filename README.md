<p align="center">
  <img src="docs/icon.png" width="160" alt="Swiftwarden icon">
</p>

<h1 align="center">Swiftwarden</h1>

<p align="center">
  A fast, native Bitwarden client for macOS, written in Swift and SwiftUI.<br>
  Autofill in any app, Touch ID unlock, and a 5 MB app with zero dependencies.
</p>

<p align="center">
  <a href="https://github.com/list-jonas/Swiftwarden/actions/workflows/ci.yml"><img src="https://github.com/list-jonas/Swiftwarden/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/list-jonas/Swiftwarden/releases/latest"><img src="https://img.shields.io/github/v/release/list-jonas/Swiftwarden?sort=semver" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-blue?logo=apple" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-6-orange?logo=swift" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-green" alt="GPL-3.0"></a>
</p>


<p align="center">
  <img src="docs/screenshot.png" width="900" alt="Swiftwarden showing a vault with logins, cards and notes, and the GitHub login with a live verification code">
</p>

---

Swiftwarden works with **bitwarden.com**, **bitwarden.eu** and **self-hosted** servers (official Bitwarden or Vaultwarden). It runs quietly in the menu bar, fills logins into browsers and native apps through the macOS Accessibility API, and keeps everything end-to-end encrypted exactly like the official clients.

## Install

### Homebrew

```sh
brew tap list-jonas/swiftwarden https://github.com/list-jonas/Swiftwarden
brew trust --tap list-jonas/swiftwarden
brew install --cask swiftwarden
```

Update with `brew upgrade --cask swiftwarden`. On Homebrew versions without `brew trust`, skip that line.

### Manual download

Download `Swiftwarden-<version>.dmg` from the [latest release](https://github.com/list-jonas/Swiftwarden/releases/latest), open it and drag Swiftwarden onto the Applications folder. The app is not signed with an Apple Developer ID, so remove the download quarantine once:

```sh
xattr -dr com.apple.quarantine /Applications/Swiftwarden.app
```

### First start

1. Log in with your server, email and master password.
2. Grant **Accessibility** access when asked (System Settings → Privacy & Security → Accessibility). Autofill needs it.
3. Optionally turn on Touch ID or a PIN in Settings → Security.

Swiftwarden adds itself as a login item and starts hidden in the menu bar. Closing the window keeps it running so autofill keeps working; quit with ⌘Q or from the menu bar.

## Features

| | |
|---|---|
| **Autofill everywhere** | A small panel offers matching logins when a username or password field gets focus in any app (or only in apps, or only on websites). Cards and identities can be switched off separately, and passwords can be kept off plain HTTP pages. Websites match by the browser's page URL, native apps by bundle id (`macapp://com.example.app`). ⇧⌘L opens a searchable quick-fill palette. Fills by typing, setting the value, or pasting. |
| **Unlock** | Master password, Touch ID (key sealed in the Secure Enclave), or PIN with an attempt limit. Auto-lock on idle, sleep, screen lock, screen saver, user switch or window close, plus a global lock shortcut. Optionally require the master password every day, week or month. |
| **Privacy** | Optionally ask for Touch ID before showing, copying or autofilling passwords (every time or at most every few minutes), hide Swiftwarden from screenshots and screen sharing, and forget the login email. Making these settings less strict needs Touch ID. |
| **Vault** | Logins, cards, identities, secure notes and SSH keys. Folders, favorites, organizations and collections, trash, custom fields, multiple URIs with match detection, password history, master password re-prompt, attachments, per-item cipher keys. |
| **Accounts** | PBKDF2 and Argon2id, two-step login (authenticator, email, YubiKey OTP), new-device verification, API key login, account creation. |
| **TOTP** | Live codes with countdown ring, `otpauth://` and Steam keys, copied automatically after autofill. |
| **Security report** | Weak, reused, insecure-URL and exposed passwords (Have I Been Pwned, k-anonymity). |
| **Generator** | Passwords, passphrases (EFF wordlist), usernames and forwarded email aliases (addy.io, SimpleLogin, DuckDuckGo, Firefox Relay, Forward Email). |
| **Send** | Text and file Sends with expiry, access limits and passwords. |
| **Import / export** | Bitwarden JSON (plain and password protected), CSV, and CSV from Chrome, Edge, Firefox, Safari, 1Password and others. |
| **Menu bar** | Search, copy username, password or code, generate a password, lock. |
| **AI agents** | Agents such as Claude Code or Codex can sign in to websites with logins you approve with Touch ID, without ever seeing the password or code, save the API keys and test accounts they create, and run commands with secrets from your vault. See [AI agents](#ai-agents). |

## AI agents

Swiftwarden can let AI agents use your logins without handing them your passwords, much like [1Password for Agents](https://1password.com/blog/1password-for-ai-agents). Turn it on in **Settings → Agents**, then connect your agent:

```sh
claude mcp add swiftwarden -- /Applications/Swiftwarden.app/Contents/Helpers/sw mcp
codex mcp add swiftwarden -- /Applications/Swiftwarden.app/Contents/Helpers/sw mcp
```

Other MCP clients run the same command: `/Applications/Swiftwarden.app/Contents/Helpers/sw` with the argument `mcp`. Approvals can take longer than some clients wait for a tool by default. In Codex, set `tool_timeout_sec = 180` under `[mcp_servers.swiftwarden]` in `~/.codex/config.toml`.

**Signing in to websites.** The agent opens a sign-in page in your browser and calls `request_logins`. Swiftwarden shows who is asking, what for, and the matching logins. You approve with Touch ID. The agent then calls `sign_in`, and Swiftwarden fills the username, password and verification code into the page itself, submits it and checks that the page moved on. The agent only ever learns the title, username and website of the logins you approved.

**Getting a login, like [Bitwarden Agent Access](https://github.com/bitwarden/agent-access).** For browsers the agent drives itself (Playwright, headless or test browsers, in-app previews), APIs and tools, the MCP tool `get_login` or `sw get` hands the approved login to the agent: username, password and the current verification code. You approve with Touch ID, and the approval lasts for that agent session. You can turn this off in Settings → Agents; `sign_in` and `sw run` keep working.

```sh
sw get --domain github.com                                   # {"credential":{"password":…,"totp":…,"username":…},"domain":"github.com","success":true}
sw get --id <item id> --field password | docker login -u me --password-stdin
sw run --domain db.example.com --env PGUSER=username --env PGPASSWORD=password -- psql
sw run --domain example.com --env-all -- ./deploy.sh         # SW_USERNAME, SW_PASSWORD, SW_TOTP, …
```

**Secrets for commands.** `sw run` starts a command with secrets from your vault in its environment, after you approve:

```sh
sw run --env GITHUB_TOKEN=sw://GitHub/token -- gh release create v1.0
NPM_TOKEN=sw://npm sw run -- npm publish
sw run --env-file .env -- npm start      # .env lines may hold sw:// references
```

A reference is `sw://<item name or id>/<field>`. The field is `password` (the default), `username`, `totp`, `notes`, `url`, or the name of a custom field. Secrets that show up in the command's output are replaced with `<concealed by Swiftwarden>`. Homebrew links `sw` into your PATH. With a manual install, use the command shown in Settings → Agents.

**Saving what agents create.** When an agent creates an API key, a token or a test account, it can save it to your vault. You see the new item and confirm with one click. Agents can only add items, never change or delete existing ones. The MCP tool `save_item` can let Swiftwarden generate the password. The agent never sees it but can still type it into a sign-up form with `sign_in` or pass it to a command with `sw run`. From the command line, `sw save` reads the secret from standard input, so it goes straight from the command that created it into the vault:

```sh
stripe keys create --json | jq -r .secret | sw save --title "Stripe test key" --field "API key"
sw save --title "Staging test user" --username qa@example.com --website https://staging.example.com --generate
```

New items go into the folder agents are limited to, if you chose one, and their notes say which agent saved them and when.

**How it stays safe**

- Off until you turn it on. You can limit agents to one folder. Items with master password re-prompt are never offered.
- Every approval that releases a secret needs Touch ID or your Mac password, even right after unlocking, so an agent that can click on your screen can't approve its own request. The system prompt names the logins or the command being approved. Requests nobody answers are denied after two minutes, and requests from an agent that quits disappear.
- Swiftwarden fills only into the active tab of a browser whose code signature it verifies, and only when the address the page itself reports matches one of the item's saved websites. It never fills embedded frames. Passwords only go into protected password fields, never over plain HTTP unless the item is saved with an `http://` address. Fills run one at a time, are typed rather than pasted (nothing goes through the clipboard), and stop if another window comes to the front. The fields are cleared again if the sign-in doesn't go through.
- Approvals belong to one agent session and cover exactly the items and fields you approved. They end when the agent quits, when the vault locks, or after the time you choose (8 hours by default). You can end them from the menu bar or Settings at any time.
- The app listens on a socket in its private support folder and only answers its own bundled `sw` binary, checked by code signature through the connection's audit token. The prompt names the requesting program from the process tree, not from what the agent claims. `sw run` shows the full path of the program it will start and flags variables such as `NODE_OPTIONS` or `DYLD_INSERT_LIBRARIES` that could make it run other code.
- Every request is recorded in an activity log, encrypted with your vault key.

**Fewer approvals.** Settings → Agents → Fewer Approvals lets you trade some of this for convenience. Each option is off by default, and making one less strict needs Touch ID:

- **Use without asking:** pick a folder whose items agents may use without a prompt, for signing in to websites, for commands, or both.
- **Ask before agents save new items:** turn off to save without confirming.
- **Share approvals between sessions of the same agent:** approve once for Claude Code instead of once per session.
- **Keep approvals when the vault locks:** after an idle lock, the agent only asks you to unlock.
- **Confirm approvals with Touch ID:** turn off to approve with a click. An agent that can control your screen could then click Approve itself.
- **Approvals last up to:** choices go up to 7 days.

Anything that happens without asking shows a short notice in the corner of the screen and is recorded in the activity log.

`sw run` is weaker by nature: the command receives the secret, and a command can send it anywhere, which the output masking can't prevent (and secrets shorter than 4 characters aren't masked). Approve only commands you trust, and prefer **Allow Once**. Likewise, an agent that drives the browser itself (through Playwright or the DevTools protocol) could read a filled password field back from the page before the form is submitted.

## Security

- All cryptography is implemented with CommonCrypto, CryptoKit and Security.framework: AES-CBC + HMAC, RSA-OAEP, PBKDF2, HKDF and a pure-Swift Argon2id verified against RFC 9106.
- Your master password and decrypted vault never leave the device. The local sync cache stays encrypted with your vault keys, exactly as the server sends it.
- Secrets are stored in the macOS Keychain with `WhenUnlockedThisDeviceOnly`. Touch ID unlock wraps the key with a Secure Enclave key bound to the current biometric set.
- Autofill verifies the code signature of browsers before trusting the page URL they report.
- No telemetry and no third-party code.

Found a vulnerability? Please open a [private security advisory](https://github.com/list-jonas/Swiftwarden/security/advisories/new) instead of a public issue.

## Build from source

Requires Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
git clone https://github.com/list-jonas/Swiftwarden.git
cd Swiftwarden
scripts/install.sh     # Release build → /Applications/Swiftwarden.app, then starts it
```

| Script | What it does |
|---|---|
| `scripts/install.sh` | Builds Release, installs to `/Applications` and launches it |
| `scripts/dev.sh` | Builds and runs **Swiftwarden Dev** next to your installed app |
| `scripts/build.sh [Release\|Debug]` | Builds into `dist/` |
| `scripts/dmg.sh` | Packs `dist/Swiftwarden.app` into a drag-to-install DMG (`pip3 install dmgbuild`) |

To work in Xcode, run `xcodegen generate` and open `Swiftwarden.xcodeproj`.

### Dev app

The Debug configuration builds a separate app, **Swiftwarden Dev**: its own bundle id (`com.listjonas.swiftwarden.dev`), settings, keychain items and data folder, an orange icon, a hammer menu bar icon and ⌥⌘L as the quick-fill shortcut. Your everyday install stays untouched while you work on the code.

Local builds are ad-hoc signed, so macOS asks for Accessibility and Keychain access again after each reinstall.

### Project layout

```
Core/                     Swift package, no UI
  Sources/SwiftwardenCore/
    Crypto/               EncString, AES/HMAC, RSA, KDFs, Argon2id
    API/                  server environments, HTTP client, token refresh
    Vault/                models, sync, TOTP, generator, import/export, URL matching
    Agent/                app ↔ sw protocol, sw:// references, output masking
  Tests/                  unit and integration tests
App/
  Sources/App/            entry point, app state, lock, storage, preferences
  Sources/Views/          SwiftUI screens
  Sources/Autofill/       Accessibility observer, panels, hotkey, fill methods
  Sources/Agent/          agent access: socket server, approvals, sessions, browser sign-in
CLI/                      the sw tool: MCP server and sw run (bundled in Contents/Helpers)
  Resources/              Liquid Glass icons (AppIcon.icon, AppIconDev.icon)
Casks/                    Homebrew cask
```

### Tests

```sh
cd Core && swift test
```

Unit tests cover BLAKE2b, Argon2id, PBKDF2, EncString, RSA, TOTP, the generator, strength scoring, URL matching, CSV parsing and encrypted export. Integration tests run against a throwaway Vaultwarden and are skipped unless their environment variables are set:

```sh
docker run -d --name vw -e SIGNUPS_ALLOWED=true -p 8787:80 vaultwarden/server
cd Core
SW_IT_EMAIL=it@test.local SW_IT_PASSWORD='Integration-Pass-123!' SW_IT_PHASE=1 swift test --filter IntegrationTests
SW_IT_EMAIL=it@test.local SW_IT_PASSWORD='Integration-Pass-123!' SW_IT_PHASE=2 swift test --filter IntegrationTests
SW_SEED_EMAIL=demo@test.local SW_SEED_PASSWORD='Demo-Password-123!' swift test --filter 'SeedTests|OrgTests'
```

## Releases

CI builds and tests every push and pull request and attaches a DMG as a build artifact. Pushing a version tag publishes a release with a DMG and a zip, and updates the Homebrew cask:

```sh
git tag v0.2.0 && git push origin v0.2.0
```

## Not supported yet

- Duo and FIDO2/WebAuthn two-step login (use authenticator, email or API key login)
- SSO, trusted devices and Key Connector
- System AutoFill (AutoFill & Passwords) and passkeys. They need Apple's AutoFill Credential Provider capability, which Apple only grants to paid Apple Developer Program teams: a free Personal Team is refused when Xcode requests the provisioning profile, and a build that claims the capability without a profile is killed at launch. Swiftwarden's own autofill uses the Accessibility API instead.
- Several accounts at once
- Bitwarden's SSH agent

## Contributing

Issues and pull requests are welcome. Keep the app dependency-free, run `swift test` in `Core`, and use the dev app for manual testing.

## License

[GPL-3.0](LICENSE). You are free to use, fork and modify Swiftwarden. If you distribute a modified version, it has to stay open source under the same license.

Swiftwarden is an independent project and is not affiliated with or endorsed by Bitwarden Inc. Bitwarden is a trademark of Bitwarden Inc.
