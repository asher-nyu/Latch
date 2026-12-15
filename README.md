# Latch

Latch fills saved usernames and passwords on sign-in pages in Safari for Mac. You choose when to sign in and whether to save logins automatically.

## Get started

1. Open Latch from Applications. If setup appears, review the options and click **Continue**. Click the Safari compass in the Latch toolbar. Turn on **Latch** in Safari Settings → Extensions.
2. On a sign-in page you trust, use the Latch toolbar key to allow website access. A site can read filled values before you submit. Private Browsing needs separate permission in Safari’s extension settings.
3. Choose **Add Login** in Latch or sign in on the site. If a toolbar prompt appears, check the website and username, then choose **Save**, **Update** or **Not Now**.
4. Return to the site. Latch fills empty, visible fields and leaves submission to you. If several accounts are saved and there’s no unique match or default, Latch asks you to choose one. To set a default, select **Use by Default** in the login’s options menu.

## Automatic saving

Starting in 1.0.5, **Automatically Save Logins** and **Automatically Update Latch** start on in setup. Confirm your choices with **Continue**. If 1.0.4 left no saved choice, Latch shows setup once. When you submit a supported form and Latch can identify a single account, it saves or updates that login in this Mac’s Keychain without asking each time. Different usernames stay separate. This also applies in Private Browsing where you’ve allowed access.

The toolbar key briefly shows a checkmark when Latch saves the login. An exclamation point means the save failed. Latch can’t tell whether the site accepted your password. You can edit or delete an incorrect entry in Latch. Change **Latch → Automatically Save Logins** at any time.

## Two-step sign-in

If a site asks for a username first, choose **Continue** yourself. Latch can match the password step in the same tab on the same HTTPS origin. If the site asks only for a username, choose **Save** when prompted. In **Add Login**, leave the password blank for a username-only entry.

If a work portal redirects to a different sign-in service, grant access there and save a separate login. Check the site shown in each prompt.

## Matching websites in Safari

The extension checks the exact HTTPS hostname and port first. If that address has any saved logins, only those are available there. Starting in 1.0.2, a login saved for `example.com` also works on `www.example.com` by default, and vice versa. This includes existing logins. If either address was paused in an earlier version, resume autofill there before using the pair. Updating a shared login changes the original entry and keeps one password history.

This applies only to a registrable domain and its `www` address on the standard HTTPS port (443). Latch checks the ICANN and PRIVATE sections of the [bundled Mozilla Public Suffix List](Shared/public_suffix_list.txt) locally. Other subdomains, such as `login.example.com`, and nonstandard ports require their own entries.

To restrict a login to its saved address, select it in Latch, open **Login Options** (•••) and turn off **Also Fill on [other address]**. Safari’s website permissions still apply.

To stop autofill on a website, change Latch’s website access in Safari Settings. For sites paused in an earlier version, choose **Resume Autofill** in Latch when you want to restore access. Latch skips recognized verification codes. Browser authentication dialogs and custom sign-in controls may need manual entry.

Starting in 1.0.3, Latch can fill a sign-in form embedded directly in a visible popup. The form must identify both the username and current password fields. The frame and the page must share the same HTTPS hostname and port, including any `www` prefix. Latch skips hidden, nested and sandboxed frames and embedded sign-up forms.

If a form sends your login to a different website, Latch leaves it blank by default without prompting on page load. You can type and submit the form yourself. To enable autofill on a supported form, open the Latch key in Safari’s toolbar, review both addresses and choose **Always Allow This Form**. Approval covers one login for that exact page and destination. Revoke it in **Login Options**. Latch skips saving on these forms.

## Managing logins

Click the pin beside **Edit** or right-click a sidebar entry and choose **Pin Login**. Pinned entries appear first in the library and in search results. Pins are independent of your autofill default.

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

For a live Safari check, use a dedicated HTTPS test site and fictional credentials. Submit the form, choose **Save** in the toolbar prompt, then return to the sign-in page. Verify both fields fill without submitting. Change the username and check that the previously filled password clears. Remove the test account afterward.

## Direct distribution

Latch uses a Developer ID release for macOS 26 and later. Download the disk image from [the Latch website](https://latch.asher-nyu.com/), drag Latch into Applications, then open it to finish setup in Safari. The website also hosts the [support guide](https://latch.asher-nyu.com/support/) and [privacy information](https://latch.asher-nyu.com/privacy/).

Sparkle checks for updates while the host app runs. Choose **Latch → Check for Updates…** to request a check or **Latch → Automatically Update Latch** to change the default. The host uses the Sparkle installer and downloader services. Neither Safari nor the credential provider handles app updates. The author signs the feed and each disk image. Latch checks both signatures using its embedded public key.

### Preparing a release

Keep all three bundle identifiers, the signing team and the shared Keychain access group stable across releases. The signing Mac needs a Developer ID Application identity with its private key, an Xcode team account, the Apple notarytool profile named `Latch`, the existing Sparkle key under `com.asherbloom.Latch`, and Vercel access to `asher-nyu/latch`. If the notary profile is missing, run `Distribution/Set Up Notarization.command` locally. Apple validates the app-specific password and stores it in Keychain. Keep signing keys and passwords outside the project and website. Back up the Developer ID and Sparkle private keys securely before changing Macs.

Increase `CURRENT_PROJECT_VERSION` in `Config/Shared.xcconfig` for every update, set the marketing version, and use a new release directory. Run each stage from the project root. The final command publishes to production.

```sh
version=$(awk '/^MARKETING_VERSION / {print $3}' Config/Shared.xcconfig)
build=$(awk '/^CURRENT_PROJECT_VERSION / {print $3}' Config/Shared.xcconfig)
release="$PWD/Releases/$version-$build"
sh Distribution/archive.sh "$release"
sh Distribution/package.sh "$release"
sh Distribution/publish.sh "$release"
```

The archive script runs the automated suite, archives both architectures and uses Apple's Developer ID notarization workflow. The packaging script checks the app ticket, builds the Finder layout, signs and notarizes the DMG, staples its ticket, and generates a signed Sparkle feed. The publisher verifies the release and stages only public files in a temporary folder, then checks the download bytes and feed over HTTPS. Preserve already published versioned images in `Releases/` so older feed URLs remain valid. Avoid editing a signed feed by hand.

After the public checks pass, the publisher writes a checksum next to the versioned DMG. Keep that file with the image. Future deployments include only previous downloads with verified publication checksums. To keep extra copies of Latch out of Safari, you can archive the `Notarized` folder as `Notarized.zip` with its parent folder intact. The publisher can read that archive directly.

Run a final update check on a clean install. For the second and later versions, also test a real upgrade from the preceding build and verify website permissions and existing Keychain entries.
