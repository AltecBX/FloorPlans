#!/bin/bash
# Installs an earlier version in the simulator, makes a project with it, puts
# this version over the top, and checks the project is still there. Losing a
# contractor's jobs in an update is the one bug there is no coming back from.
#   Scripts/check-update.sh [folder]
set -euo pipefail
OUT=${1:-update-check}
mkdir -p "$OUT"
# Saves exactly what version 1.7 (build 17) saved, and can make its own sample.
OLD=767ab2e
HERE=$PWD
git worktree add --detach "$HERE/build/old" "$OLD" > /dev/null
build() { # source folder, products folder
  (cd "$1"
   SCHEME=$(xcodebuild -list -json -project JerryFieldPlans.xcodeproj | python3 -c 'import json,sys; s=json.load(sys.stdin)["project"]["schemes"]; print(next(x for x in s if "Core" not in x))')
   xcodebuild build -project JerryFieldPlans.xcodeproj -scheme "$SCHEME" -configuration Debug \
     -destination 'generic/platform=iOS Simulator' -derivedDataPath "$2" \
     CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO > "$2.log" 2>&1 \
     || { grep -E "error:" "$2.log" | sort -u | head -40; exit 1; })
  find "$2/Build/Products" -maxdepth 2 -name '*.app' | head -1
}
OLDAPP=$(build "$HERE/build/old" "$HERE/build/sim-old")
NEWAPP=$(build "$HERE" "$HERE/build/sim-new")
ID=$(defaults read "$NEWAPP/Info.plist" CFBundleIdentifier)
DEVICE=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
c=[(k,x) for k,v in d.items() if "iOS" in k for x in v if "Pro Max" in x["name"]]
print(sorted(c,key=lambda t:(t[0],t[1]["name"]))[-1][1]["udid"])')
xcrun simctl boot "$DEVICE"; xcrun simctl bootstatus "$DEVICE" -b > /dev/null

look() { # name: what is in the database now
  local support; support="$(xcrun simctl get_app_container "$DEVICE" "$ID" data)/Library/Application Support"
  sqlite3 "$support/default.store" "select 'projects', count(*) from ZPROJECTRECORD union all select 'plans', count(*) from ZSNAPSHOTRECORD union all select 'measurements', count(*) from ZMEASUREMENTRECORD union all select 'notes', count(*) from ZNOTERECORD;" > "$OUT/$1.txt"
  sqlite3 "$support/default.store" "select name from pragma_table_info('ZPROJECTRECORD');" | sort > "$OUT/$1-columns.txt"
  find "$support/FieldPlan" -type f | sed "s|.*/FieldPlan/||" | sort > "$OUT/$1-files.txt"
}
setaside() { compgen -G "$(xcrun simctl get_app_container "$DEVICE" "$ID" data)/Library/Application Support/Damaged Database*" > /dev/null; }

xcrun simctl install "$DEVICE" "$OLDAPP"
SIMCTL_CHILD_FP_SCREEN=project xcrun simctl launch "$DEVICE" "$ID" > /dev/null
sleep 12; xcrun simctl terminate "$DEVICE" "$ID"; sleep 2
look before
xcrun simctl install "$DEVICE" "$NEWAPP"          # over the top, as Xcode does
xcrun simctl launch "$DEVICE" "$ID" > /dev/null
sleep 10; xcrun simctl io "$DEVICE" screenshot --type=png "$OUT/after-update.png" > /dev/null 2>&1
xcrun simctl terminate "$DEVICE" "$ID"; sleep 2
look after
if setaside; then echo "FAILED: the update set the old database aside"; exit 1; fi

echo "Before:"; cat "$OUT/before.txt"; echo "After:"; cat "$OUT/after.txt"
grep -q "projects|1" "$OUT/before.txt" || { echo "FAILED: the old version made no project, so nothing was tested"; exit 1; }
cmp "$OUT/before.txt" "$OUT/after.txt" || { echo "FAILED: records changed"; exit 1; }
grep -qi deletedat "$OUT/after-columns.txt" || { echo "FAILED: the new version did not open this database"; exit 1; }
LOST=$(comm -23 "$OUT/before-files.txt" "$OUT/after-files.txt")
[ -z "$LOST" ] || { echo "FAILED: files gone after the update:"; echo "$LOST"; exit 1; }
echo "The update kept everything."

# Now wreck the project list. The projects must come back from their folders,
# with every plan still in the file it was in.
SUPPORT="$(xcrun simctl get_app_container "$DEVICE" "$ID" data)/Library/Application Support"
rm -f "$SUPPORT/default.store-wal" "$SUPPORT/default.store-shm"
head -c 200000 /dev/urandom > "$SUPPORT/default.store"
xcrun simctl launch "$DEVICE" "$ID" > /dev/null
sleep 12; xcrun simctl io "$DEVICE" screenshot --type=png "$OUT/after-damage.png" > /dev/null 2>&1
xcrun simctl terminate "$DEVICE" "$ID"; sleep 2
setaside || { echo "FAILED: a damaged database was not noticed"; exit 1; }
look rebuilt
echo "Rebuilt:"; cat "$OUT/rebuilt.txt"
cmp "$OUT/before.txt" "$OUT/rebuilt.txt" || { echo "FAILED: the rebuild lost records"; exit 1; }
cmp <(grep "/snapshots/" "$OUT/after-files.txt") <(grep "/snapshots/" "$OUT/rebuilt-files.txt") \
  || { echo "FAILED: the rebuild renamed plan files"; exit 1; }
echo "A damaged project list was rebuilt."
