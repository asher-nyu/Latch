# Latch

Latch fills saved usernames and passwords on sign-in pages in Safari for Mac. You choose when to sign in and whether to save logins automatically.

## Get started

1. Open Latch from Applications. If setup appears, review the options and click **Continue**. Click the Safari compass in the Latch toolbar. Turn on **Latch** in Safari Settings → Extensions.
2. On a sign-in page you trust, use the Latch toolbar key to allow website access. A site can read filled values before you submit. Private Browsing needs separate permission in Safari’s extension settings.
3. Choose **Add Login** in Latch or sign in on the site. If automatic saving is off, check the site and username in the Latch prompt, then choose **Save**, **Update** or **Not Now**.
4. Return to the site. Latch fills empty, visible fields and leaves submission to you.

## Switching accounts

Open the Latch key in Safari’s toolbar and choose a username. Latch replaces the email on the sign-in form and fills the matching password when the site asks for it. If you typed a password yourself, clear that field before switching.

With one saved login, Latch fills it automatically. With several, the account marked **Last Used** fills the next blank form. If none is marked, choose an account or type a username.

As soon as Latch fills the account you choose, **Last Used** moves to that account in both Safari and the Mac app. You can refresh the page without signing in and Latch will fill the same account again. If you type a different login, Latch remembers it when the site advances to verification or completes sign-in.

## Automatic saving

Starting in 1.0.5, **Automatically Save Logins** and **Automatically Update Latch** start on in setup. Confirm your choices with **Continue**. If 1.0.4 left no saved choice, Latch shows setup once. When you submit a supported form and Latch can identify a single account, it saves or updates that login in this Mac’s Keychain without asking each time. Different usernames stay separate. This also applies in Private Browsing where you’ve allowed access.

The toolbar key briefly shows a checkmark when Latch saves the login. An exclamation point means the save failed. Latch looks for signs that sign-in completed, including when the site loads a new account page at the same address. It cannot independently verify the password. You can edit or delete an incorrect entry in Latch. Change **Latch → Automatically Save Logins** at any time.

## Two-step sign-in

If a site asks for a username first, choose **Continue** yourself. Latch can match the password step in the same tab on the same HTTPS origin. If the site asks only for a username, choose **Save** when prompted. In **Add Login**, leave the password blank for a username-only entry.

Starting in 1.1.2, Latch recognizes visible sign-in fields inside web components that use open shadow DOM. If the email stays on screen and **Continue** reveals a password field, Latch checks the form again before filling the password. Hidden fields and closed shadow trees remain out of reach.

If a work portal redirects to a different sign-in service, grant access there and save a separate login. Check the site shown in each prompt.

On Shutterstock, the desktop dialog and the full sign-in page use one **accounts.shutterstock.com** login. Latch leaves the website’s chosen view in place. With automatic saving enabled, Latch checks for a signed-in profile on the homepage or **My Account** after you submit.

## Matching websites in Safari

The extension checks the exact HTTPS hostname and port first. If that address has any saved logins, only those are available there. Starting in 1.0.2, a login saved for `example.com` also works on `www.example.com` by default, and vice versa. This includes existing logins. If either address was paused in an earlier version, resume autofill there before using the pair. Updating a shared login changes the original entry and keeps one password history.

This applies only to a registrable domain and its `www` address on the standard HTTPS port (443). Latch checks the ICANN and PRIVATE sections of the [bundled Mozilla Public Suffix List](Shared/public_suffix_list.txt) locally. Other subdomains, such as `login.example.com`, and nonstandard ports require their own entries.

To restrict a login to its saved address, select it in Latch, open **Login Options** (•••) and turn off **Also Fill on [other address]**. Safari’s website permissions still apply.

To stop autofill on a website, change Latch’s website access in Safari Settings. For sites paused in an earlier version, choose **Resume Autofill** in Latch when you want to restore access. Latch skips recognized verification codes. Browser authentication dialogs and custom sign-in controls may need manual entry.

Latch can fill a visible sign-in form embedded directly in a page. The form must identify both the username and current password fields. The frame can use the page’s own address or a separate HTTPS host under the same registrable domain. For example, a dialog on **photos.example.com** can use the same login page you visit directly at **accounts.example.com**. Latch checks both fields are visible and keeps the login with the account host. Hidden, covered, nested and sandboxed frames and embedded sign-up forms are skipped.

If a form sends your login to a different website, Latch leaves it blank by default without prompting on page load. You can type and submit the form yourself. To enable autofill on a supported form, open the Latch key in Safari’s toolbar, review both addresses and choose **Always Allow This Form**. Approval covers one login for that exact page and destination. Revoke it in **Login Options**. Latch skips saving on these forms.

## Managing logins

The sidebar updates when Safari saves a login, even while Latch is in the background. It shows the root domain for a single host and the full addresses when several hosts share a domain. Open a login to see its exact address. Two accounts on the same site count as two logins. When you search, the count shows how many logins match out of the total.

Click the pin beside **Edit** or right-click a sidebar entry and choose **Pin Login**. Pinned entries appear first in the library and in search results. Pinning a login leaves the last used account unchanged.

Starting in 1.0.7, the app automatically requests icons directly from each visible login’s HTTPS host, even if you previously turned icons off. If standard paths fail, it checks up to 64 KB of the home page for icon links on the same origin. Requests reveal your IP address to the site and omit cookies and login details. Latch caches icons in memory and shows a letter while an icon loads or if one is unavailable.

Search by website or username. Click the username or password to copy it, or click the eye to show a password for up to 15 seconds. Latch marks copied passwords as concealed and local to this Mac. While running, it clears them after 60 seconds if the clipboard hasn’t changed. Copied usernames have no timer.

Starting in 1.0.1, Latch keeps up to 10 previous passwords per login in **Password History**. Replacing a password or choosing **Remove current password** moves the old one there. The current password shows its save date when available. Logins saved in 1.0 may have no date. History shows when each password was replaced. **Clear History…** keeps the current login. Deleting a login also deletes its history.

The app, Safari extension and optional macOS password provider share Latch’s Keychain items on this Mac. Private windows use the same saved logins when permitted. Latch has no remote vault or registration service.

## Import a CSV file

Click the document icon with the right-pointing arrow in the toolbar or press **Shift-Command-I**. Select a UTF-8 CSV up to 16 MB with URL, Username and Password columns. Review the HTTPS logins, select the ones to add and choose **Import**. Existing entries stay unchanged. Keep the file private and delete it immediately afterward because it contains readable passwords.

## Local Setup

Clone the GitHub repository into the current folder. Make sure the folder is empty before running this command.

```sh
git clone git@github.com:asher-nyu/Latch.git .
```

## Build and test

Open `Latch.xcodeproj` in Xcode, select the Latch scheme and My Mac, and build with the configured signing team. The app targets macOS 26 or later. Use the same signing team for the app and both extensions.

Run the checks from the project folder after building with Xcode.

```sh
sh Tests/run.sh
```

The WebKit checks use in-memory HTML, fictional accounts and a simulated Safari message bridge. The CSV and two-step sign-in checks use synthetic records. The library checks use offscreen views and a disposable pasteboard to test search, password masking and clipboard expiry. Run just these checks with `sh Tests/run-library-tests.sh`. The signed Keychain checks use separate, temporary test applications and a unique test access group. They require a development identity and a matching wildcard provisioning profile.

Run `python3 -B Tests/run-vault-tests.py --returns-only` to check sign-in after logout, a page refresh and a fresh visit. Simulated layouts start with empty records in an isolated Keychain. WebKit sends the form events through a test bridge to Latch’s sign-in and storage code. The return checks use only the saved record. Run `sh Tests/run-shutterstock-frame-tests.sh` to check embedded forms using two temporary HTTPS origins and simulated Safari messages. These checks do not authenticate to any live service.

Run `sh Tests/run-same-path-tests.sh` to exercise real HTTPS form submissions against a local server that simulates rejection and success at the same URL. The test uses a simulated Safari bridge and verifies that only the sign-in fields fill on a fresh visit.

For a live Safari check, use an authorized test account. With **Automatically Save Logins** enabled, click **Log In** and confirm the website shows a signed-in state. Confirm Latch saved the login automatically, sign out, then revisit the sign-in page in a fresh Safari window. Verify both fields fill without clicking either one. Submit the autofilled form and confirm the website accepts it. Sign out and remove the test login from Latch afterward.

For two-step pages, verify the email fills before choosing **Continue** and the password fills only when the site shows it. Record a two-factor challenge separately from a completed sign-in. A field match, a simulated dashboard, or an entry in the library alone cannot confirm a successful return visit.

## Direct distribution

Latch uses a Developer ID release for macOS 26 and later. Download the disk image from [the Latch website](https://latch.asher-nyu.com/), drag Latch into Applications, then open it to finish setup in Safari. The website also hosts the [support guide](https://latch.asher-nyu.com/support/) and [privacy information](https://latch.asher-nyu.com/privacy/).

Sparkle checks for updates while the host app runs. Choose **Latch → Check for Updates…** to request a check or **Latch → Automatically Update Latch** to change the default. The host uses the Sparkle installer and downloader services. Neither Safari nor the credential provider handles app updates. The author signs the feed and each disk image. Latch checks both signatures using its embedded public key.

### Preparing a release

Keep all three bundle identifiers, the signing team and the shared Keychain access group stable across releases. The signing Mac needs a Developer ID Application identity with its private key, an Xcode team account, the Apple notarytool profile named `Latch`, the existing Sparkle key under `com.asherbloom.Latch`, and Vercel access to `asher-nyu/latch`. If the notary profile is missing, run `Distribution/Set Up Notarization.command` locally. Apple validates the app-specific password and stores it in Keychain. Keep signing keys and passwords outside the project and website. Back up the Developer ID and Sparkle private keys securely before changing Macs.

From the project root, preview the release plan without changing any files or contacting external services.

```sh
/bin/bash ./push-to-main.sh --dry-run
```

To test a signed candidate before publishing, run the preparation step on the signing Mac.

```sh
/bin/bash ./push-to-main.sh --prepare
```

Preparation assigns the version and build number before running the automated tests. It respects a higher version you have already set in `Config/Shared.xcconfig`. Otherwise it increments the patch number and build number. It builds for Apple silicon and Intel, notarizes the app and DMG, and signs the Sparkle feed. Test the installer in `Releases/<version>-<build>/Updates/` on a clean install and as an upgrade. Check Safari permissions and existing Keychain entries.

If users need a fresh update of the same app, run `/bin/bash ./push-to-main.sh --prepare-reissue` once on the signing Mac. This creates a local candidate with a higher version and build number. The normal publishing command checks the installer and feed against their saved checksums and publishes that candidate once. Subsequent unchanged pushes leave the release alone.

### Publishing from main

```sh
/bin/bash ./push-to-main.sh
```

| What changed since the last publication | What the command does |
| --- | --- |
| App, Safari extension, credential provider, shared code, bundled assets or build inputs | Reuses the prepared DMG or prepares one, publishes the website and signed update to Vercel, pushes to main, then verifies the GitHub release download. |
| Explicitly prepared reissue | Publishes the verified installer and update under the new version. |
| Website only | Deploys the site with the existing installer and signed feed. |
| Documentation, tests or release automation only | Pushes project changes without creating an update. |
| No changes | Leaves the version, installer and update feed alone. |

Keep the publication receipts, signed feeds and `inputs.json` files in `Releases/`. The command compares the current app and website with the last published files. A version edit alone does not qualify as an app change. If you change the app after preparing a candidate, the command assigns a new build number and preserves the prior installer.

For a new release, the command verifies the production downloads before pushing. GitHub Actions checks the versioned installer against its SHA-256 receipt and attaches that same DMG to [GitHub Releases](https://github.com/asher-nyu/Latch/releases). The command then checks the public GitHub download against the published installer. If delivery fails after Vercel goes live, rerun the command with the same source to finish delivery without rebuilding the installer.
