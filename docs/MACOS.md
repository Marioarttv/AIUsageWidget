# AI Usage Widget for macOS

## Install and run

The quickest way is the ready-made app from the [latest release](https://github.com/Marioarttv/AIUsageWidget/releases/latest): see [Install on macOS](../README.md#install-on-macos). It is a universal build (Apple silicon and Intel), signed ad hoc rather than notarized, so macOS asks once before opening it.

To build it yourself: requires macOS 13+, Xcode to build, Codex CLI signed in with a ChatGPT subscription, and Claude Code signed in with a Claude subscription. Antigravity is optional (see [Antigravity](#antigravity)). The build targets the current Mac's architecture.

```sh
./macOS/scripts/install.sh
```

The installer puts the app in `~/Applications/AI Usage Widget.app` and opens it. Quit the app before reinstalling. The app is a menu-bar utility and does not add a Dock icon. Reopening it from Finder opens its menu-bar view. Only one instance runs at a time.

`AI_WIDGET_UNIVERSAL=1 ./macOS/scripts/build-app.sh` builds for both architectures, as the release workflow does. The build uses an existing Apple Development signing identity when available, without creating certificates or downloading profiles. Override it with `AI_WIDGET_SIGNING_IDENTITY`; use `-` for ad-hoc local signing. A stable signing identity is recommended to retain Keychain access across rebuilds. This local build is not notarized for public distribution.

## Display and controls

- **Desktop mode** is the default: the panel sits above the desktop icons and below application windows. It appears on desktop Spaces without appearing in the application switcher.
- **Pin** switches to a floating panel above normal windows. Full-screen behavior depends on the active Space and macOS; system/security surfaces retain their own ordering.
- **Drag the AI USAGE title** to reposition the panel. The position and display mode persist. Disconnecting a display brings an offscreen panel back onto an available display.
- **The Claude, ChatGPT and Gemini marks in the menu bar** show what is left of Claude, Codex and Antigravity for the shortest reported window. With several ChatGPT accounts tracked, the ChatGPT mark has one number: the average of what each account has left, which is the share of their combined allowance left when the plans are the same size. An account whose weekly limit is used up counts as 0%. Hover over the menu-bar item for each account's own number. Click for the complete widget; right-click for quick show/hide, pin, and quit commands. Unknown, expired, or failed readings show a dash in the menu bar.
- **Used-up weekly limits:** once a weekly limit runs out, the shorter limits it covers show 0% as well, in orange, with “Weekly used up · 4d 5h” (when it resets) beside them; hover for the exact time and what is left of the window itself. Limits only cover their own quota: a Claude model's weekly limit doesn't zero the session, a spent Claude week zeroes everything, a Codex limit bucket covers its own windows, and an Antigravity model group covers its own windows.
- **Further limits** take one line each, with a short reset countdown and a bar. When the cards are taller than the display, they scroll.
- **⋯** contains show/hide, reposition, launch at login, refresh intervals, both alert toggles, a test notification, notification settings, ChatGPT account choices, Claude connection access, and automatic Claude sign-in renewal.
- **Renewal dates** sit at the foot of each subscription, beside “Updated …”. Click the date (or **Renewal date** under Claude, whose sign-in doesn't report billing) to open a calendar in a small card under it; the panel doesn't grow. Pick the day, choose *Monthly*, *Yearly*, or *Ends* (cancelled), and **Save**; clicking anywhere else closes the card without saving. The section then shows “Renews 26 Nov” or “Ends 26 Nov”; a renewing date moves on to the next month or year by itself, and a dot in the calendar marks the next renewal. For Claude, the date is on claude.ai → Settings → Billing. **Remove** hides it. Dates are kept only in the widget's settings.
- **Refresh While Visible** (1–30 minutes, default 3) sets how often readings refresh while the panel or menu-bar view is on screen; the panel footer shows it. **Refresh While Hidden** (5–60 minutes, default 10) applies while the panel is hidden or fully covered; it is never shorter than the visible interval. Intervals under three minutes poll Claude's rate-limited usage endpoint more often and are more likely to meet its backoff.
- **↻** refreshes manually. Requests still respect the provider's minimum interval and rate-limit backoff.
- Hover over a reset time for the exact local date and time. Expired windows show “awaiting update” instead of inventing a full allowance. Failed readings retain visibly dimmed last-known data with an explanation.

## Multiple ChatGPT accounts

The panel shows one Codex section per tracked ChatGPT account, labeled with the account's email and plan. Under each account, “Renews or ends 17 Nov” shows when the current paid period ends (“Paid until 28 Oct”, in orange, once it has passed without a recorded renewal), as ChatGPT last recorded it in that sign-in; hover for the exact time. The sign-in doesn't say whether the plan was cancelled, so the date is when it either renews or ends, and it updates when Codex renews the sign-in. Click it to set whether it renews or ends (for example after cancelling); **Use ChatGPT's Date** in the calendar goes back to the reported date. Each account has its own readings, low-allowance alerts, and reset notifications; notification titles name the email when more than one account is tracked.

- **Main sign-in:** the Codex CLI's own sign-in (`CODEX_HOME` or `~/.codex`). It is always shown.
- **Codex Subscription Router:** every signed-in account in `~/.codex-mux/state.json` is found automatically, including accounts disabled for routing. Router slots without a sign-in are skipped, and an account that matches one already listed appears once. Paid accounts are shown by default; free-plan accounts are listed but off until you turn them on.
- **Codex sign-in folders:** **⋯ → ChatGPT Accounts → Add Codex Sign-In Folder…** adds any Codex home that contains `auth.json`, for example one signed in with `CODEX_HOME=~/.codex-second codex login`. Turning an added folder off removes it.

Use the checkmarks in **⋯ → ChatGPT Accounts** to show or hide each account. New router sign-ins are picked up at the next refresh.

Each extra account is read by starting the Codex CLI with `CODEX_HOME` set to that account's folder, exactly as for the main sign-in. To list accounts, the widget reads only the email, plan, account ID, and paid-period end from each `auth.json`; it never stores or logs tokens. The CLI may renew an account's sign-in as usual while reading it, as Codex Subscription Router does.

## Antigravity

The panel shows an Antigravity section, and the menu bar a Gemini mark, once the Antigravity CLI is found and signed in. The large number is the Gemini 5-hour limit; below it are the Gemini weekly limit, the *Claude and GPT* group (5-hour and weekly on one row, with a bar for the lower), and any further limit, such as *Gemini 4 Argon · Weekly*. Within each group, models share a weekly and a 5-hour limit. Click **Renewal date** to enter when your Google AI plan renews (Antigravity doesn't report it). Turn the section off in **⋯ → Show Antigravity**.

- **Where the CLI is found:** `antigravity` or `agy` on PATH, in `/opt/homebrew/bin`, `/usr/local/bin` or `~/.local/bin`, then the copy T3 Code installs (`~/.t3/tools/antigravity-acp/…`, the active release only, once its install has finished). Only a native CLI binary qualifies, never the Antigravity editor's `antigravity` launcher or another script.
- **How it is read:** at each refresh the widget runs `antigravity -p /usage --output-format json` once, in an empty private folder (`~/Library/Application Support/AIUsageWidget/antigravity-workspace`), with no model turn, update check, log file or listening port, and stops it after 35 seconds at most. The CLI owns the Google sign-in, which it keeps in the login Keychain (item `gemini`), and renews it as needed. The widget only checks that the item exists, reading its attributes, never the token.
- **Signed out:** the CLI would open a browser to sign in. The widget runs it without a PATH, so it can't, and stops it as soon as it asks for a login. The section then says *Sign-in expired · Open Antigravity in T3 Code* (or *Run antigravity in Terminal*). Signing in there fixes it; the widget doesn't start the CLI again for that sign-in until it changes, you press ↻, or half an hour has passed.

## Subscriptions & credits

Click the card icon in the panel header (or **⋯ → Subscriptions & Credits…**, or right-click the menu-bar item) to open a window with every AI plan and prepaid balance in one place. It follows the system's light or dark appearance.

- **Accounts.** Claude, each tracked ChatGPT sign-in and Antigravity appear by themselves; their renewal dates are the same ones as on the usage cards, so editing either changes both. A ChatGPT account follows its sign-in's account ID, so another login in the same Codex folder never inherits its dates or credits. Use **Add** for ElevenLabs, Venice, Atlas Cloud, Claude API credits or any other prepaid balance. Each account has a group (*In use*, *Not in the payer order*, *Drained or out of use*) and an optional payer order (“pays 1st”).
- **What is read live.** ChatGPT sign-ins: prepaid Codex credits, from the same `account/rateLimits/read` reading as the limits. ElevenLabs (`GET /v1/user/subscription`, plus `GET /v1/user` to recognise two keys of the same account): credits used and left, monthly refill, yearly or monthly billing, a scheduled cancellation, the next invoice and its discount, voice slots. Venice (`GET /api/v1/api_keys/rate_limits`, which works with an inference key): USD, DIEM and bundled-credit balances and the API tier. Atlas Cloud (`GET /public/v1/balance`, a model API key that starts with `apikey-` and has balance read permission; management keys are refused): available, frozen and bonus balance.
- **Entered by hand.** Renewal or end dates with a price, free periods with a cancel window (“cancel from … until before …, then $22 / month”), a balance with its “as of” day, a date when the whole balance expires, and prepaid top-ups that each expire on their own date (one year by default, as for Atlas Cloud and Claude API credit). For top-ups the view assumes the oldest credit is used first, so a top-up that expires loses only what the balance holds beyond the top-ups that expire later. Venice doesn't document whether unused bundled credits carry over, so they aren't counted as lost.
- **The view.** A *Needs you* banner (a cancel window that is open, credits lost within 2 days, a charge within 3 days, a key that fails, a low balance, or a date, balance or key still to enter), totals (credits usable now, the next two “spend by” dates, the next refills, prepaid money), a *Coming up* calendar, and one card per account with refresh, billing page and edit buttons. A dot on the menu-bar item and the panel's card icon shows that something needs you.
- **Coming up** is a month calendar: weeks start on your locale's first weekday, today is highlighted and past days are dimmed. Each event sits on its local day as a small chip coloured by kind (refill, plan end or credits lost, renewal or charge, credits expire, cancel window opens, free period ends), up to three per day and then “+N”; events within 7 days have an orange outline. A yearly ElevenLabs plan refills its credits every month, so each later monthly refill up to its yearly renewal or end is drawn too; only the next one warns, counts in the totals or goes to `subscriptions.json`. If a yearly plan's refill passed since its last reading, the card moves it on a month and assumes the full plan until the account is read again. A free period's cancel window is drawn as a band across the days it covers, so you can see when cancelling is safe. Use the arrows or **Today** to move between months. Events stay on the calendar after they happen (dimmed, for 400 days), even once a reading has moved on to the next refill or renewal: each check remembers what is coming, and whatever passes by the next check is logged in `credits.json`. A date changed or removed before it came is never logged, and a deleted account's history goes with it. Click a day to list its events below the grid (account, what happens, amount, time); with no day selected, the next five events are listed.
- **Keys** are pasted in the account editor (⌘V or its **Paste** button) and saved straight to the login Keychain, one generic-password item per account under the service `com.mariomanzocco.aiusagewidget.credits`; the editor never shows them again. **Add → Import ElevenLabs Keys from .env Files…** reads `ELEVENLABS_API_KEY`-style lines (also `XI_API_KEY` and numbered variants) from the files you choose; a key that belongs to an account already listed fills in its missing key instead of adding it twice. Keys are read from the Keychain without any prompt, only for a refresh, and never logged, cached or written to a file.
- **Refresh.** Keyed accounts are read on the widget's normal refresh loop, at most every 30 minutes each; **Refresh all** and each card's refresh button read now. A network problem keeps the last reading; a rejected key is shown on the card.

**Notifications** (choose them under **Notifications** in the window; each is sent once):

- Credits that will be lost (a refill, a plan end, an expiring balance or top-up): 7 days, 2 days and 1 day before, only when at least 5% of the plan (adjustable) or $1 is left. Each expiry day is checked on its own, so a small expiring top-up never hides a larger one. A first sighting inside a later stage sends only that stage.
- A charge: 3 days before, with the amount.
- A free period: when its cancel window opens, and a last warning 3 days before it ends. This works on any account and also while its key fails, since the dates are your own.
- A prepaid balance below the warning amount set on the account; it warns again only after the balance has recovered above 110% of it.
- Optional, off by default: a refill that happened, and a morning summary from 8:00.

Retired accounts, failed readings and readings older than six hours never warn about amounts or charges read from a service; dates you entered still warn. A renewal date you entered counts until the end of that day. Alert history is kept in `credits.json`.

### subscriptions.json

After each check the widget writes `~/Library/Application Support/AIUsageWidget/subscriptions.json` (private to the user) for scripts and agents. It never contains a key. Dates are ISO 8601; money is in the account's currency (USD unless set).

```jsonc
{
  "version": 1,
  "updatedAt": "2026-12-01T09:00:00Z",
  "accounts": [{
    "id": "…", "label": "Studio", "service": "elevenLabs",   // claude, codex, antigravity, claudeAPI, elevenLabs, venice, atlasCloud, other
    "kind": "refillPlan",                                    // limitPlan, refillPlan, prepaid
    "group": "active", "payerRank": 1,                       // active, spare, retired
    "style": "monthly", "tag": "creator · monthly",          // yearly, student, monthly, ending, drained, prepaid, limit
    "left": 39000, "limit": 100000, "unit": "credits",       // unit "USD" for prepaid money
    "balances": [{"unit": "credits", "amount": 39000}],
    "updatedAt": "…", "error": null, "hasKey": true,
    "lossAt": "…", "lossAmount": 39000, "lossReason": "refills",   // refills, ends, expire, expires
    "cancelBefore": null, "ended": false,
    "missing": [],                                           // "renewal date", "balance", "API key"
    "notes": ["…"],
    "plan": {"next": "…", "cycle": "monthly", "reported": false, "price": 22, "currency": "USD"},
    "refillAt": "…", "endsAt": null, "nextInvoiceAt": "…", "nextInvoiceAmount": 22,
    "cancelWindow": {"opens": "…", "freeUntil": "…", "costAfter": "$22 / month"},
    "topUps": [{"amount": 25, "purchased": "…", "expires": "…"}]
  }],
  "timeline": [{"date": "…", "accountId": "…", "account": "Studio", "service": "elevenLabs",
                "kind": "refill", "title": "Studio refills to 100,000", "charge": null, "atRisk": 39000, "unit": "credits"}],
  "needsYou": [{"accountId": "…", "reason": "cancelNow", "text": "…"}]
}
```

`history` lists events that already happened (the last 400 days, oldest first), with the same fields as `timeline` except `atRisk`.

Fields that don't apply are `null` or left out (`plan`, `refillAt`, `cancelWindow` and `topUps` only appear when known). Timeline kinds: `refill`, `planEnds`, `renewal`, `charge`, `creditsExpire`, `cancelWindowOpens`, `freePeriodEnds`; it lists events from two days ago on. Reasons: `cancelNow`, `losing`, `charge`, `missing`, `keyFailed`, `lowBalance`.

### Setting up accounts from the command line

For scripted setups, with the widget quit:

```sh
APP="$HOME/Applications/AI Usage Widget.app/Contents/MacOS/AIUsageWidget"
"$APP" --import-credit-accounts accounts.json   # adds or replaces accounts by id (a JSON array of accounts, dates ISO 8601)
"$APP" --set-credit-key <account-id> < keyfile  # the first line of standard input (a pipe or file, never typed) becomes the key
"$APP" --list-credit-accounts                   # ids, services, labels, whether the service uses a key and whether one is stored
"$APP" --subscriptions                          # opens the window of the running widget
```

`--set-credit-key` only accepts an existing account whose service uses a key, and stores the key through the app itself (replacing any older item), so the app reads it later without a Keychain prompt. An import that changes an account's service removes its stored key. Requests never follow redirects, so a key only ever reaches its service's own host.

## Notifications

Allow notifications on first launch. Use **Send Test Notification** to verify the delivery path. If permission was denied, enable the app in **System Settings → Notifications**. Focus, notification style, and screen-sharing settings can affect banners and sound.

The two toggles are independent and enabled by default:

1. **Below 10%:** only windows whose reported duration is five hours qualify, and not while a used-up weekly limit already holds them at 0%. Exactly 10% remaining does not trigger a warning. Already-low windows warn on first connection; subsequent polls and app restarts do not repeat that warning for the same window.
2. **Usage reset:** all tracked windows qualify, including weekly and model-specific weekly limits. A window that wasn't used before the reset is skipped, as are windows under a used-up weekly limit (they stay at 0% after their own reset). The app compares fresh provider observations. An advanced reset boundary after the old boundary has passed confirms rollover, even if the new window is already partly used. A return to an idle zero-use window without a reset date can also confirm rollover. An early reset requires zero use and an advanced boundary. The app never spends a reset credit.

Reset messages for multiple windows on the same provider are grouped when detected together. Clicking a notification opens the menu-bar view. A first reading establishes a baseline without a historical reset alert. Notification history and baselines survive restart; delayed, unsent events expire to avoid stale alerts.

Small changes in a provider's reported reset timestamp are treated as jitter within the same window, so they do not duplicate low-allowance alerts or imply a new reset.

Detection happens at the next successful refresh while the Mac is awake: at the **Refresh While Visible** interval (default three minutes) while the panel or menu-bar view is on screen, and at the **Refresh While Hidden** interval (default ten minutes) while the panel is hidden or fully covered by other windows. Opening the menu-bar view catches up immediately; uncovering the panel catches up within a minute. The app also schedules a check near known reset times, subject to provider throttling. No alerts can be detected while the app is quit, the Mac is asleep, or providers are inaccessible. A wake triggers a refresh. The app does not keep the Mac awake.

## Usage connections and privacy

- **Codex:** invokes the installed native CLI's documented `account/rateLimits/read` over stdio, after the initialization handshake, once per tracked ChatGPT account. The CLI owns sign-in and authentication. No model requests, conversation reads, reset-credit redemption, or listening network port are used. The short-lived process exits after the reading, with a bounded timeout. Homebrew/npm and common native CLI locations are supported. A CLI account can differ from the account selected in the Codex desktop app.
- **Claude:** reads the existing `Claude Code-credentials` item from the macOS Keychain through `/usr/bin/security`, the same way Claude Code reads it. Claude Code creates the item with that tool, so the read is silent and keeps working after Claude Code renews its sign-in. If that read fails, the app queries the Keychain directly without a prompt; **Connect Claude…** allows macOS to request access. The credentials-file fallback is also supported, including `CLAUDE_CONFIG_DIR`; custom-directory Keychain identities are not currently queried. The token is kept in memory only, until it nears expiry or Claude rejects it; it is never logged or written to the app's files.
- **Claude sign-in renewal:** Claude Code's access token lasts about eight hours, and Claude Code renews it only while it runs. With **Renew Claude Sign-In Automatically** (in **⋯**; off for new installations since 1.3.0, while installations from before keep it on), the widget renews a lapsed sign-in the way Claude Code does: it holds Claude Code's own refresh lock (`~/.claude/.oauth_refresh.lock` and `~/.claude.lock`), re-reads the Keychain item, and renews only if the token is still expired, then saves the renewed tokens back into `Claude Code-credentials` through `/usr/bin/security`. Claude Code then picks up the renewed sign-in instead of renewing it a second time; two simultaneous renewals would spend the same single-use refresh token and sign you out. Renewal applies only to the default Keychain item, never to `CLAUDE_CONFIG_DIR` or the credentials file, and `--check` never renews. If Claude refuses the renewal, the panel asks you to sign in to Claude Code again. With the setting off, renewal is left to Claude Code: open Claude Code to renew an expired sign-in. Renewing writes Claude Code's sign-in on your behalf, which Anthropic's [policy on subscription sign-ins](https://code.claude.com/docs/en/legal-and-compliance#authentication-and-credential-use) doesn't explicitly cover, so it is opt-in.
- **Antigravity:** runs the CLI's own `/usage` command, as described under [Antigravity](#antigravity). The CLI owns sign-in and renewal; the widget never reads the token.
- Claude's account-usage endpoint is not a public, stable API and can change. The app honors HTTP 429 and `Retry-After`, including date-form headers. It does not install or change Claude status-line configuration.

Usage snapshots and alert history are stored in `~/Library/Application Support/AIUsageWidget/usage.json`; credit readings and credit alert history in `credits.json` beside it. The directory is private to the user. Preferences use the `com.mariomanzocco.aiusagewidget` defaults domain. No conversation content or authentication tokens are stored there.

Menu-bar marks use [Simple Icons](https://simpleicons.org) path data (CC0); the logos are trademarks of Anthropic, OpenAI and Google. Simple Icons has no Antigravity mark, so Antigravity uses the Google Gemini mark.

Interface documentation: [Codex app server](https://learn.chatgpt.com/docs/app-server), [Claude credential storage](https://code.claude.com/docs/en/authentication).

## Performance

The app links only Apple frameworks and the system Swift runtime. There is no Electron, web view, Node service, polling shell, or persistent Codex helper. Network work runs off the main thread. Idle display updates happen once per minute and stop when both views are hidden. Refreshes slow to the hidden interval (default ten minutes) while nothing is watched (the panel counts as covered when one window above it contains it entirely; this check reads window bounds only), and the Claude sign-in is read from the Keychain only when needed, not on every refresh. The menu-bar image is redrawn only when a reading changes. Refresh timers use tolerance for macOS timer coalescing and pause on screen/system sleep. The interface uses solid fills, without continuous animations or blur effects. Launch at login is optional.

## Build and verify

```sh
swift test --package-path macOS --jobs 4
./macOS/scripts/build-app.sh
"$HOME/Applications/AI Usage Widget.app/Contents/MacOS/AIUsageWidget" --check
```

`--check` prints only connection status, window counts, and the email of each tracked ChatGPT account, and checks Antigravity when its CLI is installed and the section is on. It does not start the widget, request Keychain interaction, renew the Claude sign-in, or send notifications. A failed provider gives exit code 1.

With the installed app running, this requests a small runtime report:

```sh
"$HOME/Applications/AI Usage Widget.app/Contents/MacOS/AIUsageWidget" --diagnostics
cat "$HOME/Library/Application Support/AIUsageWidget/diagnostics.json"
```

To draw the panel and the menu-bar item with built-in sample readings (fictional accounts, no sign-ins read and nothing sent), for screenshots such as the website's:

```sh
"macOS/build/AI Usage Widget.app/Contents/MacOS/AIUsageWidget" --render-demo site/img
```

It writes `macos-panel.png`, `macos-subscriptions.png`, `macos-menubar-light.png` and `macos-menubar-dark.png` at 2× and exits. It has to run from inside the built app.

`diagnostics.json` includes `claudeRenewals`, the number of sign-in renewals since launch, and under `antigravity` whether the CLI was found, its path, whether T3 Code manages it, and since when its sign-in has needed renewing.

Core tests cover the Subscriptions & credits rules (ElevenLabs, Venice, Atlas Cloud and Codex credit parsing, free-period cancel windows, refills against cancellations, yearly against monthly plans, oldest-first top-up expiry, staged and once-only credit alerts, low-balance re-arming, .env key import and tolerant account storage), Claude sign-in renewal requests, token merging, and Claude Code's refresh lock, Antigravity parsing, CLI discovery and its browser-proof environment, used-up weekly limits zeroing the windows they cover, ChatGPT account discovery, deduplication, and per-account alerts, as well as parsing, missing/zero values, dynamic durations, multiple quota buckets, strict alert thresholds, persistent deduplication, reset confirmation, stale/out-of-order observations, and permission-delay recovery. Set `AIW_KEYCHAIN_TESTS=1` to add a Keychain write/read round trip on a scratch item (never Claude Code's). Live UI, credentials, sign-in renewal against Claude, and macOS notification delivery are separate runtime checks.

## Remove

Disable **Launch at Login**, quit from the menu bar, and remove `~/Applications/AI Usage Widget.app`. If desired, separately remove `~/Library/Application Support/AIUsageWidget` and the app's preferences. Claude, Codex and Antigravity sign-ins are unaffected.
