# Releasing Humanist

Operational notes for taking a `Scripts/run-app.sh` build and turning
it into something you can hand to another person — signed, notarized,
packaged in a DMG, hosted on GitHub Releases. Optional Sparkle
auto-updates at the end.

**Where this stands (January 2027).** The only published release is
`v1.0.0-beta` from May 2026, a zip that isn't notarized. `build-app.sh`
signs with a Developer ID certificate when the Mac has one. Nobody has
notarized a build yet, and `Scripts/build-dmg.sh` in section 6 is a
proposal, not a file in the repository. `Info.plist` still says 0.1.0.

The app carries Tesseract (15 dylibs and the English, ancient Greek,
Latin and Hebrew data) and `humanist-cli`; `Scripts/build-app.sh` signs
each of them. Two optional parts are too big to carry, and setup sheets
in the app install them: Surya 2.5 (about 1.5 GB) and Ollama's models.

This document covers two distribution stages:

- **Pre-flight** (the section right below) — share the current build
  with a small group of testers without an Apple Developer Program
  membership. Works today; testers see one Gatekeeper warning that
  they get past in System Settings.
- **Public release** (sections 1–11) — Developer ID + notarization +
  DMG + GitHub Releases for distribution to people you can't talk to.

---

## Pre-flight: sharing builds with testers (no Developer Program required)

The fastest path to "send the app to a few people" — what's actually
appropriate while you're still iterating and only handing builds to
people you know. Skips the entire Developer Program / notarization /
DMG track.

### What testers will see

The build today is signed with your Apple Development certificate
(when the keychain has one). For another machine, this
is functionally equivalent to ad-hoc signing — Apple Development
isn't a distribution cert, so Gatekeeper treats it the same way it
treats unsigned binaries:

1. Tester downloads the .zip and unzips (Finder does this on
   double-click).
2. They drag `Humanist.app` to `/Applications` (or wherever).
3. **First double-click** is blocked, because Apple hasn't checked the
   app. They dismiss the alert.
4. They open **System Settings → Privacy & Security**, scroll to
   **Security**, click **Open Anyway**, and enter their password. The
   button is there for about an hour after the blocked attempt.
5. macOS remembers the override. Subsequent launches are silent.

Right-click → Open no longer gets past this: Apple removed that in
macOS 15, and Humanist needs macOS 26.

### Build and zip the .app

```sh
# Build with the pinned Apple Development cert (the default)
Scripts/run-app.sh

# Use ditto, not zip(1) — preserves bundle structure, code-signing
# metadata, and extended attributes that plain zip mangles.
cd build
ditto -c -k --keepParent Humanist.app Humanist.zip

# Verify the zip round-trips cleanly
ditto -x -k Humanist.zip /tmp/zip-check && \
    codesign --verify --deep --strict /tmp/zip-check/Humanist.app && \
    echo "OK"
rm -rf /tmp/zip-check
```

The May 2026 zip was 20 MB; check the size of yours. Share it as a link
from Drive, Dropbox or iCloud Drive, since many mail providers stop at
25 MB.

### Build and zip the CLI

The app already contains the CLI, at
`Humanist.app/Contents/MacOS/humanist-cli`. For testers who want it
alone, send it with `Humanist_Pipeline.bundle`. The bundle holds the
word lists, and conversions stop without it:

```sh
swift build --product humanist-cli -c release
DIR="$(swift build --show-bin-path -c release)"
STAGE="$(mktemp -d)/humanist-cli" && mkdir -p "$STAGE"
cp "$DIR/humanist-cli" "$STAGE/"
cp -R "$DIR/Humanist_Pipeline.bundle" "$STAGE/"
codesign --force --sign - "$STAGE/humanist-cli"
ditto -c -k --keepParent "$STAGE" humanist-cli.zip
```

`swift build --show-bin-path -c release` resolves the binary's
directory dynamically. `Scripts/build-app.sh` uses
`swift build -c release --arch arm64` (arch-explicit), which lands
outputs under `.build/arm64-apple-macosx/release/` rather than the
bare `.build/release/` symlink — `--show-bin-path` returns the
right directory either way. `codesign --force --sign -` is the
ad-hoc sign you want for tester distribution.

The ad-hoc sign suppresses the
"unsigned-binary" Terminal warning on first run; testers may still
need to grant permission once via System Settings → Privacy &
Security → "Allow Anyway" if Gatekeeper escalates.

### Tester quick-start (paste into the email / DM)

````markdown
# Humanist build — first launch

1. Download `Humanist.zip`, double-click to unzip.
2. Drag **Humanist.app** to your `/Applications` folder.
3. **First launch only:** double-click the app; macOS blocks it. Go to
   System Settings → Privacy & Security, scroll to Security, and click
   **Open Anyway**. You can double-click normally from then on.
4. Walk through the welcome sheet. It offers **Surya 2.5** (about
   1.5 GB), which reads scans with columns or tables better. Skip it
   if you don't need it.
5. Drop some EPUBs or a PDF on the Library window.

For the CLI (optional):

```sh
unzip humanist-cli.zip
cd humanist-cli
chmod +x humanist-cli
mkdir -p ~/.local/bin
mv humanist-cli Humanist_Pipeline.bundle ~/.local/bin/
~/.local/bin/humanist-cli --help
```

Requires macOS 26 (Tahoe) on Apple Silicon. Bug reports / weird
output → let me know.
````

### When something goes wrong on the tester's end

Three failures show up most often. None require rebuilding.

- **"Humanist is damaged and can't be opened. You should move it to
  the Trash."** — macOS quarantined the bundle on download and
  Gatekeeper isn't letting them through. Have them run:

  ```sh
  xattr -d com.apple.quarantine /Applications/Humanist.app
  ```

  Then double-click. This skips the System Settings step.

- **App moves itself to Trash on launch.** OCSP-revoked-cert
  symptom. Build with
  `HUMANIST_ADHOC_SIGN=1 Scripts/run-app.sh` and re-send — ad-hoc
  signing sidesteps the cert-validity check.

- **Setup wizard install hangs.** Surya / Tesseract / Ollama
  install commands stream output via the wizard's log pane; if
  that pane stays empty for >30 s the underlying `Process` is
  probably waiting on a sudo prompt or interactive confirmation
  that wasn't surfaced. Ask the tester to run the install command
  manually in Terminal. Surya 2.5's command is shown in its setup sheet:
  ```sh
  brew install tesseract-lang      # more Tesseract languages
  ollama pull qwen3.5:9b           # local chat
  ```

### When to graduate from pre-flight to a real release

Move on to sections 1–11 below when:

- You're sending builds to more than ~10 people.
- Testers start asking how to get past the macOS warning.
- You want updates to install automatically (Sparkle).
- You're listing the app somewhere public.

For "second laptop, three friends, a colleague" — pre-flight is
fine indefinitely.

---

## Prerequisites

- **Apple Developer Program membership** (\$99/year). Without this you
  cannot get a Developer ID Application certificate, and without that
  certificate you cannot notarize. Ad-hoc signing is fine for testing
  but Gatekeeper will warn on every first-launch on every machine that
  hasn't seen the app before.
- **Xcode + command-line tools.** `notarytool`, `stapler`, `codesign`,
  `hdiutil`, and `productbuild` all ship with Xcode.
- **An app-specific password for your Apple ID.** Generate at
  appleid.apple.com → Sign-In and Security → App-Specific Passwords.
  Store it once via `xcrun notarytool store-credentials` (see step 4).
- **A Mac on the oldest macOS you support (26).** Homebrew's Tesseract
  libraries are built for the macOS they were installed on, and
  `build-app.sh` copies them into the app. A build made on macOS 27
  carries libraries marked for 27, and OCR with them is untested on 26.
  Check with `vtool -show-build` on `Contents/Frameworks/*.dylib`.
- **GitHub CLI (`gh`)** if you're using GitHub Releases for hosting.

---

## 1. Get the Developer ID certificate

In Xcode → Settings → Accounts → your Apple ID → Manage Certificates →
`+` → "Developer ID Application". Xcode generates the cert and
private key in your login keychain.

Verify it's there:

```sh
security find-identity -v -p codesigning
```

You should see something like:

```
1) ABCDEF1234567890... "Developer ID Application: Your Name (TEAMID)"
```

Copy the full identity string (`Developer ID Application: ...`). The DMG and
CLI steps read it from `HUMANIST_SIGNING_IDENTITY`; the app build doesn't
need it.

The `TEAMID` in parentheses is your 10-character Team ID. Note it down
separately — you'll need it for notarization.

---

## 2. Sign with the Developer ID cert

Nothing to edit. `Scripts/build-app.sh` picks a "Developer ID
Application" certificate by itself when the keychain has one, and
otherwise falls back to Apple Development and then ad-hoc signing. It
already signs the bundled dylibs, `humanist-cli` and the app with the
hardened runtime (`--options runtime`) and a secure timestamp
(`--timestamp`), which notarization requires. Don't set
`HUMANIST_ADHOC_SIGN` for a release build.

Verify the signature is real (not ad-hoc):

```sh
codesign -dvv build/Humanist.app 2>&1 | grep -E "Authority|TeamIdentifier|Timestamp"
```

Should show "Developer ID Application" with your name, your TEAMID and a
timestamp.

### Entitlements

`BundleAssets/Humanist.entitlements` holds one entitlement,
`com.apple.security.cs.disable-library-validation`. It lets an ad-hoc
or Apple Development build load the bundled Tesseract dylibs. In a
Developer ID build everything carries the same team, so it may no longer
be needed; test Tesseract before removing it, because the app can also
load Homebrew's copy.

App Sandbox is *off*. That's intentional: the setup wizards spawn
`uv` and `brew`, and the app writes to `~/Library/Application Support`
and reads files from anywhere on disk. Distribution outside the App
Store doesn't require it.

---

## 3. Test the signed build locally before submitting

```sh
Scripts/build-app.sh
codesign --verify --strict --verbose=2 build/Humanist.app
spctl --assess --type execute --verbose=4 build/Humanist.app
```

`spctl` will say "rejected" because the app isn't notarized yet — but
the Authority line should show your real Developer ID. If it shows
"unknown" something is wrong with the signing step.

Launch the app once locally to confirm the hardened runtime didn't
break anything. The two areas most likely to surface issues:
- The `Process` spawns in the setup wizards (`uv`, `brew`). Hardened
  runtime restricts dyld injection but doesn't restrict spawning;
  these should be fine.
- Surya 2.5's helper (when Surya is later installed). Same
  story — `Process` is allowed.

---

## 4. Set up notarization credentials (one time)

Generate an app-specific password at
[appleid.apple.com](https://appleid.apple.com) → Sign-In and Security
→ App-Specific Passwords. Don't reuse your Apple ID password.

Store the credential in the keychain so you don't have to pass it on
every submission:

```sh
xcrun notarytool store-credentials "humanist-notary" \
    --apple-id "your@apple.id" \
    --team-id "TEAMID" \
    --password "xxxx-xxxx-xxxx-xxxx"   # the app-specific password
```

`humanist-notary` is the profile name you'll reference in subsequent
`notarytool` calls.

---

## 5. Notarize

`notarytool` accepts a directory, a zip, a DMG, or a pkg. The
simplest path is to zip the .app, submit, and re-build the DMG after
stapling.

```sh
ditto -c -k --keepParent build/Humanist.app build/Humanist.zip

xcrun notarytool submit build/Humanist.zip \
    --keychain-profile "humanist-notary" \
    --wait
```

`--wait` blocks until Apple finishes scanning (typically 1–5 minutes
for a small app). You'll get one of:

- **`Accepted`** — proceed to staple.
- **`Invalid`** — fetch the log:
  ```sh
  xcrun notarytool log <submission-id> --keychain-profile humanist-notary
  ```
  The most common rejections at this stage:
  - missing hardened-runtime flag → re-sign with `--options runtime`
  - missing secure timestamp → re-sign with `--timestamp`
  - unsigned binary inside the bundle → grep for it; should not happen
    with the wizard-based approach but check `Resources/codemirror/`
    just in case
  - unauthorized entitlement → review `Humanist.entitlements`

After acceptance:

```sh
xcrun stapler staple build/Humanist.app
xcrun stapler validate build/Humanist.app
```

Stapling embeds the notarization ticket so Gatekeeper accepts the
app even if the user's machine is offline on first launch. Without
stapling, Gatekeeper has to phone Apple to verify — works but adds
a delay and fails offline.

Verify the final state:

```sh
spctl --assess --type execute --verbose=4 build/Humanist.app
```

Should now print `accepted ... source=Notarized Developer ID`.

---

## 6. Build a DMG

Create `Scripts/build-dmg.sh`:

```sh
#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:?usage: build-dmg.sh <version>}"
APP="build/Humanist.app"
DMG="dist/Humanist-${VERSION}.dmg"

mkdir -p dist
rm -f "$DMG"

# Stage a folder with the app + a /Applications symlink. hdiutil will
# package this as a read-only DMG.
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

hdiutil create \
    -volname "Humanist ${VERSION}" \
    -srcfolder "$STAGE" \
    -ov -format UDZO \
    "$DMG"

rm -rf "$STAGE"

# DMGs need to be signed too; the notarization ticket attached to the
# .app inside doesn't carry over to the wrapper.
codesign --force --sign "${HUMANIST_SIGNING_IDENTITY}" --timestamp "$DMG"

# And the DMG itself wants its own notarization pass.
xcrun notarytool submit "$DMG" --keychain-profile humanist-notary --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

echo "Built and notarized: $DMG"
```

Make it executable:

```sh
chmod +x Scripts/build-dmg.sh
```

Run after the .app is built and stapled:

```sh
Scripts/build-dmg.sh 1.0.0
```

Result: `dist/Humanist-1.0.0.dmg`, signed and notarized, ready to
distribute.

### DMG niceties (optional)

For a polished experience, drop a background image at
`BundleAssets/dmg-background.png` and configure the DMG layout via
AppleScript or a tool like `create-dmg`. Not required for a working
release; the bare DMG with the `/Applications` symlink already gives
the standard "drag to install" UX.

---

## 7. Host on GitHub Releases

```sh
# Tag the commit
git tag -a v1.0.0 -m "Humanist 1.0.0"
git push origin v1.0.0

# Create the release with the DMG attached
gh release create v1.0.0 dist/Humanist-1.0.0.dmg \
    --title "Humanist 1.0.0" \
    --notes-file release-notes.md
```

`release-notes.md` template (per release):

```markdown
## Humanist 1.0.0

### Highlights
- (1–3 user-visible bullets)

### Install (GUI)
Download `Humanist-1.0.0.dmg`, mount, drag to Applications. First
launch offers to install **Surya 2.5** (about 1.5 GB), which reads
scans with columns or tables better. It's optional. Apple Vision and
Tesseract are built in.

### Install (CLI)
```sh
curl -L https://github.com/tcarmody/humanist/releases/download/v1.0.0/humanist-cli-1.0.0-arm64.tar.gz | tar xz
mkdir -p ~/.local/bin
mv humanist-cli Humanist_Pipeline.bundle ~/.local/bin/
~/.local/bin/humanist-cli --version
```

Or via Homebrew tap (if configured):
```sh
brew tap tcarmody/humanist
brew install humanist-cli
```

### Requires
macOS 26 (Tahoe) or later. Apple Silicon only.

### SHA-256
- DMG: `<sha256 of the DMG>`
- CLI tarball: `<sha256 of the .tar.gz>`
```

Hash both artifacts before publishing:

```sh
shasum -a 256 dist/Humanist-1.0.0.dmg dist/humanist-cli-1.0.0-arm64.tar.gz
```

Paste both digests into the release notes so users can verify
either download.

---

## 8. Documentation updates per release

For each release, before tagging:

- **`README.md`** — the install section still says what a new user
  sees. [DOCTRINE.md](DOCTRINE.md) lists which document covers what.
- **`PLANS.md`** — move shipped items out of the "Next" sections.
- **`CHANGELOG.md`** (create if missing) — running list of versions
  with their highlights.
- **In-app Welcome sheet** — does the screenshot or section list
  reflect the new release? Edit `WelcomeSheet.swift` if not.

---

## 9. Smoke-test on a clean Mac before announcing

This is the step that catches everything you assumed about your dev
machine. Find a Mac that has never run Humanist (a borrowed one, a
fresh user account, a VM):

1. Download the DMG from the GitHub Releases URL (not from local
   disk — verifies the upload worked).
2. Verify the digest matches the release notes:
   `shasum -a 256 ~/Downloads/Humanist-1.0.0.dmg`
3. Mount, drag to Applications, eject DMG.
4. Launch from Applications. Confirm Gatekeeper shows no warning
   (notarization is working).
5. Walk through the Welcome sheet end-to-end.
6. Set up Surya 2.5 from the Welcome sheet, with the command it shows.
   Quit and reopen.
7. Check that Tesseract works without Homebrew: convert a page of Greek
   or Latin on this Mac, which has none installed.
8. Convert one PDF — a known-good test case from your library.
9. Open the resulting EPUB in the editor; verify the source pane,
   preview pane, and WYSIWYG pane all render.
10. (If Cloud-mode applies) Set the Anthropic API key in Settings,
    verify a single Claude page-OCR conversion lands.

If any step fails, the release is not ready. Fix and re-run.

---

## 10. (Optional) Sparkle for auto-updates

Skip this on the first release. Add later when you have multiple
releases that warrant getting users onto the latest version
automatically.

When you do add it:

1. **Vendor Sparkle 2.x** as a Swift Package dependency:
   ```swift
   .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
   ```
   Add `Sparkle` to the `Humanist` target dependencies.

2. **Generate an EdDSA key pair** for signing updates. Sparkle
   ships a `generate_keys` tool:
   ```sh
   ./bin/generate_keys
   ```
   Stores the private key in your keychain, prints the public key.
   Add the public key to `Info.plist` as `SUPublicEDKey`.

3. **Add the feed URL** to `Info.plist` as `SUFeedURL`. Point it at a
   GitHub Pages-hosted `appcast.xml` (`https://<user>.github.io/<repo>/appcast.xml`).

4. **Initialize the updater** in `HumanistApp.init()`:
   ```swift
   let updater = SPUStandardUpdaterController(
       startingUpdater: true,
       updaterDelegate: nil,
       userDriverDelegate: nil
   )
   ```
   Plus a "Check for Updates…" menu item in the Help menu.

5. **Per release**, sign the DMG and update the appcast:
   ```sh
   ./bin/sign_update dist/Humanist-X.Y.Z.dmg
   ```
   Outputs a Sparkle signature; paste into the new `<item>` in
   `appcast.xml` along with the version, length, and download URL.
   Push `appcast.xml` to the `gh-pages` branch.

The Sparkle docs at sparkle-project.org are thorough and worth
following directly when you actually wire this up — easier than my
secondhand summary.

---

## 11. Distributing the CLI

The CLI is simpler to ship than the .app: one program and one folder,
`Humanist_Pipeline.bundle`, which must sit next to it. Conversions stop
without the word lists in it. There is no `.app` structure and no DMG.
The program uses Homebrew's Tesseract when it is installed, and Apple
Vision alone when it isn't. `--surya-2.5` also needs the helper script;
`Scripts/install-cli.sh` shows where it goes. Sections 1–5
above (Developer ID cert + `notarytool` credential setup) apply
unchanged; the differences kick in at packaging time.

### Build and sign

```sh
swift build --product humanist-cli -c release
BIN="$(swift build --show-bin-path -c release)/humanist-cli"
codesign --force \
    --options runtime \
    --timestamp \
    --sign "$HUMANIST_SIGNING_IDENTITY" \
    "$BIN"
```

`swift build --show-bin-path -c release` resolves the binary's
directory regardless of whether the most recent build was
arch-explicit (`Scripts/build-app.sh` uses `--arch arm64`, which
lands under `.build/arm64-apple-macosx/release/` rather than the
bare `.build/release/`).

No `--entitlements` flag — CLIs don't need a sandbox profile and
the entitlements file is for the `.app` bundle. The hardened-runtime
+ timestamp flags are still required for notarization.

### Notarize

`notarytool` accepts a zip; CLIs can't be submitted as a bare binary.

```sh
ditto -c -k --keepParent "$BIN" humanist-cli.zip

xcrun notarytool submit humanist-cli.zip \
    --keychain-profile humanist-notary \
    --wait
```

**Important difference from the `.app`:** you cannot `stapler staple`
a CLI binary. Stapling only works on `.app` / `.pkg` / `.dmg`
containers. For a notarized CLI, Gatekeeper verifies the
notarization online on first run instead of from an attached ticket.
This means:

- First-run requires internet access.
- Subsequent runs cache the verdict.
- Terminal-launched binaries get less Gatekeeper scrutiny than
  double-clicked apps regardless, so the notarization is mostly a
  trust signal for users who care to check rather than a hard
  blocker.

If you want a stapleable container, wrap the CLI in a `.pkg`
installer instead — `productbuild` builds one, you can `stapler
staple` it, and `pkg` installers are the convention for command-line
tools shipped through enterprise channels. For personal /
small-team distribution this is overkill; the zipped binary plus
online notarization works fine.

### Package for distribution

Tarball is the convention for CLI tools:

```sh
mkdir -p dist
cp "$BIN" dist/humanist-cli
cp -R "$(dirname "$BIN")/Humanist_Pipeline.bundle" dist/
cp Sources/HumanistCLI/README.md dist/README.md
cp LICENSE dist/ 2>/dev/null || true

VERSION="1.0.0"
TARBALL="dist/humanist-cli-${VERSION}-arm64.tar.gz"
( cd dist && tar -czf "$(basename "$TARBALL")" humanist-cli Humanist_Pipeline.bundle README.md LICENSE )
shasum -a 256 "$TARBALL"
```

Note the `arm64` in the filename. Humanist is Apple-Silicon only,
and the CLI binary is single-arch by default. If you ever produce
a universal binary (`swift build --arch arm64 --arch x86_64`),
rename to `universal2` to match Apple's convention.

### Distribute

Two channels are worth offering:

**GitHub Releases (simplest, always available)**

Users download the tarball directly:

```sh
gh release create v1.0.0 \
    dist/Humanist-1.0.0.dmg \
    dist/humanist-cli-1.0.0-arm64.tar.gz \
    --title "Humanist 1.0.0" \
    --notes-file release-notes.md
```

The release notes should include a one-liner install:

```sh
curl -L https://github.com/tcarmody/humanist/releases/download/v1.0.0/humanist-cli-1.0.0-arm64.tar.gz | tar xz
mkdir -p ~/.local/bin
mv humanist-cli Humanist_Pipeline.bundle ~/.local/bin/
~/.local/bin/humanist-cli --version
```

**Homebrew tap (richer UX for users who already use brew)**

For users on Homebrew, a tap formula lets them
`brew install <tap>/humanist-cli`. Two-step setup:

1. Create a separate repo named `homebrew-humanist` (the
   `homebrew-` prefix is required by `brew tap`).
2. Add `Formula/humanist-cli.rb`:

```ruby
class HumanistCli < Formula
  desc "Convert academic PDFs to EPUB / Markdown / HTML / DOCX / searchable PDF"
  homepage "https://github.com/tcarmody/humanist"
  url "https://github.com/tcarmody/humanist/releases/download/v1.0.0/humanist-cli-1.0.0-arm64.tar.gz"
  sha256 "<paste shasum -a 256 output>"
  version "1.0.0"
  license "MIT"

  depends_on arch: :arm64
  depends_on macos: :tahoe   # macOS 26+

  # Optional dependencies — the CLI auto-detects them at runtime.
  # Listing here gives users `brew install --with-tesseract` style
  # guidance via the caveats block below.
  # depends_on "tesseract" => :optional
  # depends_on "epubcheck" => :optional

  def install
    libexec.install "humanist-cli", "Humanist_Pipeline.bundle"
    bin.write_exec_script libexec/"humanist-cli"
  end

  def caveats
    <<~EOS
      humanist-cli works out of the box with Apple Vision OCR.
      For full functionality, install the optional dependencies:
        brew install tesseract tesseract-lang   # classical-script OCR
        brew install epubcheck                  # `humanist-cli validate`
    EOS
  end

  test do
    system "#{bin}/humanist-cli", "--version"
  end
end
```

3. Users install:

```sh
brew tap tcarmody/humanist
brew install humanist-cli
```

Per release: bump `url` + `sha256` + `version` in the formula and
push to the tap repo. Brew handles upgrade detection automatically.

### Send-to-a-friend path (no Developer ID required)

For one-off sharing — a colleague, a CI machine you control, your
own second laptop — ad-hoc signing works fine:

```sh
Scripts/install-cli.sh ~/Desktop/humanist-cli/bin   # also adds share/, for Surya 2.5
codesign --force --sign - ~/Desktop/humanist-cli/bin/humanist-cli
ditto -c -k --keepParent ~/Desktop/humanist-cli humanist-cli.zip
```

Recipient unzips, keeps the folder together, and runs
`bin/humanist-cli` from Terminal. macOS may prompt once on
first run; once approved, it runs without warnings. No
notarization required because Terminal-launched binaries are not
double-clicked apps and Gatekeeper applies a softer policy.

This is the "share with a small group of testers" path mirrored
from the `.app` story above. Identical trade-off: works fine for
people you can talk to, not the right path for public
distribution.

### Per-release CLI checklist

- [ ] `swift build --product humanist-cli -c release` succeeds.
- [ ] `codesign --verify` passes against `Developer ID Application`.
- [ ] `notarytool submit` returns `Accepted`.
- [ ] Tarball assembled with binary + `Humanist_Pipeline.bundle` +
      README + LICENSE.
- [ ] SHA-256 computed and recorded.
- [ ] If using a Homebrew tap: formula updated with new url +
      sha256 + version, pushed to the tap repo.
- [ ] Smoke test on a clean Mac:
      `curl -L <release-url> | tar xz && ./humanist-cli convert sample.pdf -f md`

## Summary checklist for shipping a release

For each version, in order:

- [ ] All commits intended for the release are on `main`.
- [ ] `PLANS.md` and `README.md` reflect the current state.
- [ ] Bump version number wherever it lives (`Info.plist`,
      `Scripts/build-app.sh`, etc.).
- [ ] `Scripts/build-app.sh`
- [ ] Local `codesign --verify` and `spctl --assess` pass with the
      Developer ID identity.
- [ ] Notarize the .app: `notarytool submit ... --wait` returns
      `Accepted`.
- [ ] `stapler staple` the .app.
- [ ] `Scripts/build-dmg.sh <version>` (signs + notarizes + staples
      the DMG).
- [ ] `swift build --product humanist-cli -c release` and sign the
      CLI binary with the same Developer ID.
- [ ] Notarize the CLI zip via `notarytool submit`.
- [ ] Tarball the CLI (`humanist-cli`, `Humanist_Pipeline.bundle`,
      `README.md`, `LICENSE`) per §11.
- [ ] Compute and record SHA-256 for both the DMG and the CLI tarball.
- [ ] `git tag` and push.
- [ ] `gh release create` with both the DMG and the CLI tarball
      attached, plus release notes that include both install
      one-liners.
- [ ] If using a Homebrew tap: bump the `humanist-cli` formula's
      `url` + `sha256` + `version`.
- [ ] Smoke test on a clean Mac: install the .app from the DMG,
      install the CLI from `curl | tar xz` (or `brew install`).
- [ ] Announce.

---

## Things this document deliberately doesn't cover

- **App Store distribution.** Sandboxing every Process spawn is a
  major refactor. Direct DMG distribution is the right model.
- **Cross-architecture builds.** Apple Silicon is the only
  supported target; Intel is best-effort. If demand surfaces,
  add `--arch x86_64 --arch arm64` to the swift build invocation
  in `build-app.sh`.
- **CI.** GitHub Actions can do every step here unattended, but the
  Developer ID cert + notary credentials need to live in encrypted
  secrets and the configuration is fiddly. Worth the effort once
  releases happen often enough to be a recurring tax.
