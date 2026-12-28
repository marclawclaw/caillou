#!/usr/bin/env bash
# Rebrands an upstream coredevices/mobileapp checkout as "Caillou", an
# unofficial build, as Core Devices asks of third-party builds
# (README "Naming your project", coredevices/mobileapp#42 and #49):
#   - the app is not named "Pebble" (launcher label: Caillou);
#   - its application id is not coredevices.coreapp;
#   - its icon is our own.
# Then applies our own changes, fork/caillou/patches/*.patch, and marks the
# version with our iteration: 2.2.0.5 becomes 2.2.0.5-1, 2.2.0.5-2, ...
# In-app text that refers to Pebble watches is referential and stays.
#
# Usage: apply.sh <upstream-checkout> <iteration 1-9>
# Fails if any expected upstream line is missing or a patch doesn't apply, so an upstream change can't
# silently produce a half-rebranded build.
set -euo pipefail

SRC=${1:?usage: apply.sh <upstream-checkout> <iteration>}
ITERATION=${2:?usage: apply.sh <upstream-checkout> <iteration>}
KIT=$(cd "$(dirname "$0")" && pwd)
OLD_ID=coredevices.coreapp
NEW_ID=io.github.marclawclaw.caillou
NAME=Caillou

die() { echo "apply.sh: $*" >&2; exit 1; }
# replace <file> <perl-regex> <replacement>: must change the file.
replace() {
  local f="$SRC/$1"
  [ -f "$f" ] || die "missing $1"
  local before; before=$(sha256sum "$f")
  perl -0pi -e "s{$2}{$3}g" "$f"
  [ "$before" != "$(sha256sum "$f")" ] || die "no match for /$2/ in $1"
}

[[ "$ITERATION" =~ ^[1-9]$ ]] || die "iteration must be 1-9, not '$ITERATION'"

# 0. Our own changes to the app, and fixes from upstream.
for p in "$KIT"/patches/*.patch; do
  [ -f "$p" ] || continue
  # Some are fixes taken from upstream ahead of their release: skip those that are in it by now.
  if git -C "$SRC" apply --reverse --check "$p" 2>/dev/null; then
    echo "apply.sh: skipped $(basename "$p"), upstream has it (delete it)"
    continue
  fi
  git -C "$SRC" apply "$p" || die "$(basename "$p") doesn't apply"
  echo "apply.sh: applied $(basename "$p")"
done

# 0b. Version. The code gets the iteration as an extra last digit, so that every
#     iteration, and the next upstream version, counts as an update.
replace androidApp/build.gradle.kts "versionName\\.set\\(gitVersionName\\)" "versionName.set(gitVersionName.map { it + \"-$ITERATION\" })"
replace androidApp/build.gradle.kts "versionCode\\.set\\(gitVersionCode\\)" "versionCode.set(gitVersionCode.map { it * 10 + $ITERATION })"

# 1. Application id (the Kotlin namespace stays coredevices.coreapp).
replace androidApp/build.gradle.kts "applicationId = \"\Q$OLD_ID\E\"" "applicationId = \"$NEW_ID\""
grep -q "applicationId = \"$NEW_ID\"" "$SRC/androidApp/build.gradle.kts" || die "applicationId not set"

# 2. Firebase placeholder config must have a client for the new id. CI
#    builds with upstream's dummy file (no Firebase project).
replace androidApp/src/google-services-dummy.json "\"package_name\": \"\Q$OLD_ID\E\"" "\"package_name\": \"$NEW_ID\""
node -e 'JSON.parse(require("fs").readFileSync(process.argv[1]))' "$SRC/androidApp/src/google-services-dummy.json" \
  || die "google-services-dummy.json no longer parses"

# 3. The app recognises its own test notification by package name.
replace libpebble3/src/androidMain/kotlin/io/rebble/libpebblecommon/notification/NotificationHandler.kt \
  "packageName == \"\Q$OLD_ID\E\" &&" "packageName == \"$NEW_ID\" &&"

# 3b. PebbleKit 2's provider authority is "<application id>.pebblekit"
#     (io.rebble.pebblekit2 builds it from the package name; companion apps
#     look it up that way), so it must follow the new id or the app crashes
#     on its first notifyChange.
replace pebble/src/androidMain/AndroidManifest.xml \
  "android:authorities=\"\Q$OLD_ID\E.pebblekit\"" "android:authorities=\"$NEW_ID.pebblekit\""

# 3c. Tasker setup help names the package to filter on (all locales).
for f in "$SRC"/experimental/src/commonMain/composeResources/values*/strings.xml; do
  if grep -q "settings_integration_tasker_step3" "$f"; then
    replace "${f#"$SRC"/}" "(%rs_package_name = )\Q$OLD_ID\E" "\${1}$NEW_ID"
  fi
done

# 4. Launcher label.
replace androidApp/src/main/res/values/strings.xml \
  '<string name="app_name" translatable="false">Pebble</string>' \
  "<string name=\"app_name\" translatable=\"false\">$NAME</string>"

# 5. Launcher icon: our adaptive vector icon replaces upstream's bitmaps.
res="$SRC/util/src/androidMain/res"
[ -f "$res/mipmap-anydpi-v26/ic_launcher.xml" ] || die "upstream launcher icon moved"
rm -f "$res"/mipmap-*/ic_launcher_foreground.webp "$SRC/util/src/androidMain/ic_launcher-playstore.png"
cp -R "$KIT/res/." "$res/"

# The PebbleKit Classic provider authority (com.getpebble.android.provider.basalt)
# is left as it is: classic companion apps look it up by that fixed name. So
# Caillou and the official app can't be installed side by side.
echo "apply.sh: rebranded $SRC as $NAME ($NEW_ID), iteration $ITERATION"
