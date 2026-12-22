#!/usr/bin/env bash
# What syncjob does to real folders: copying, deletions, the trash, exclude
# lists, odd names. Each check runs one-shot passes (syncjob <job> --once) in a
# throwaway HOME, so no systemd, no root and nothing outside it is touched.
# Needs bash, rsync and GNU coreutils.  Usage: bash tests/sync.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
SYNCJOB="$PWD/bin/syncjob"

fails=0
ok()  { printf 'ok    %s\n' "$1"; }
bug() { printf 'BUG   %s\n' "$1"; fails=$((fails + 1)); }
check() { if "${@:2}"; then ok "$1"; else bug "$1"; fi; }

# fresh HOME with one job "t" pairing ~/A and ~/B; $1 = syncman.conf lines
setup() {
    H="$(mktemp -d)"
    mkdir -p "$H/.config/syncman/jobs" "$H/A"
    printf '%s\n' "${1:-}" > "$H/.config/syncman/syncman.conf"
    # a job line with ~ on purpose: syncjob expands it
    # shellcheck disable=SC2088
    echo '~/A :: ~/B' > "$H/.config/syncman/jobs/t.job"
}
pass() { HOME="$H" XDG_CONFIG_HOME='' XDG_DATA_HOME='' XDG_STATE_HOME='' bash "$SYNCJOB" t --once >"$H/log" 2>&1; }
done_with() { rm -rf "$H"; }
trashed() { find "$H/.local/share/syncman/trash" -name "$1" 2>/dev/null | grep -q .; }

# ── copying ──────────────────────────────────────────────────────────────────
setup
echo a > "$H/A/a"; mkdir -p "$H/A/sub"; echo s > "$H/A/sub/s"
pass
check "copies both ways, ~ is the home folder" test -f "$H/B/sub/s"
echo b > "$H/B/b"; pass
check "a new file on the second side comes back" test -f "$H/A/b"
sleep 1; echo newer > "$H/B/a"; pass
check "the newer copy wins" grep -qx newer "$H/A/a"
done_with

# ── deletions off (the default) ─────────────────────────────────────────────
setup
echo a > "$H/A/a"; pass; rm "$H/A/a"; pass
check "deletions off: a deleted file comes back" test -f "$H/A/a"
check "deletions off: no state is kept" test ! -e "$H/.local/state/syncman/t"
done_with

# ── deletions on ─────────────────────────────────────────────────────────────
setup "DELETES=on"
echo 1 > "$H/A/gone"; echo 2 > "$H/A/kept"; mkdir -p "$H/A/d/e"; echo 3 > "$H/A/d/e/f"
pass
check "the first pass with deletions on deletes nothing" test -f "$H/B/gone"
rm "$H/A/gone"; rm -r "$H/B/d"; pass
check "deleted on the first side: deleted on the second" test ! -e "$H/B/gone"
check "deleted on the second side: deleted on the first" test ! -e "$H/A/d"
check "deleted files go to the trash" trashed gone
check "the trash keeps the full path" test -f "$H/.local/share/syncman/trash/t/$(date +%F)$H/A/d/e/f"
rm "$H/A/kept"; sleep 1; echo changed > "$H/B/kept"; pass
check "changed on one side, deleted on the other: the change wins" grep -qx changed "$H/A/kept"
mv "$H/A/kept" "$H/A/renamed"; pass
check "a rename is a rename on both sides" test -f "$H/B/renamed" -a ! -e "$H/B/kept"
mv "$H/B" "$H/B.away"; mkdir "$H/B"; pass
check "an empty side deletes nothing" test -f "$H/A/renamed"
check "an empty side is named in the log" grep -q "is empty" "$H/log"
done_with

setup "DELETES=on"
printf x > "$H/A/ü.txt"; printf x > "$H/A/-dash file"; echo s > "$H/A/stays"; pass
rm "$H/B/ü.txt" "$H/B/-dash file"; pass
check "non-ASCII names and a leading dash delete too" test ! -e "$H/A/ü.txt" -a ! -e "$H/A/-dash file"
done_with

setup "DELETES=on"
echo a > "$H/A/a"; pass
sed -i 's/DELETES=on/DELETES=off/' "$H/.config/syncman/syncman.conf"; pass
check "switching deletions off drops the state" test ! -e "$H/.local/state/syncman/t"
done_with

# ── the trash empties itself ────────────────────────────────────────────────
setup "TRASH_DAYS=7"
mkdir -p "$H/.local/share/syncman/trash/t/2000-01-01" "$H/.local/share/syncman/trash/t/$(date +%F)"
echo a > "$H/A/a"; pass
check "trash days older than TRASH_DAYS are emptied" test ! -e "$H/.local/share/syncman/trash/t/2000-01-01"
check "today's trash stays" test -d "$H/.local/share/syncman/trash/t/$(date +%F)"
done_with

# ── exclude lists ────────────────────────────────────────────────────────────
setup "DELETES=on"
echo '*.tmp' > "$H/.config/syncman/exclude"
echo 'cache/' > "$H/A/.syncman-ignore"
echo t > "$H/A/x.tmp"; mkdir -p "$H/A/cache"; echo c > "$H/A/cache/c"; echo k > "$H/A/keep"
pass
check "the global exclude list leaves files out" test ! -e "$H/B/x.tmp"
check ".syncman-ignore leaves folders out" test ! -e "$H/B/cache"
check ".syncman-ignore itself syncs" test -f "$H/B/.syncman-ignore"
echo t > "$H/B/x.tmp"; rm "$H/A/x.tmp"; pass
check "an excluded file is never deleted" test -f "$H/B/x.tmp"
done_with

# a file that synced before and is excluded from now on stays on both sides
nothing_trashed() { ! find "$H/.local/share/syncman/trash" -type f 2>/dev/null | grep -q .; }
setup "DELETES=on"
echo s > "$H/A/save"; mkdir "$H/A/dir"; echo d > "$H/A/dir/d"; echo k > "$H/A/keep"; pass
printf 'save\ndir/\n' > "$H/.config/syncman/exclude"; pass; pass
check "a new global exclusion deletes nothing" test -f "$H/A/save" -a -f "$H/B/save" -a -f "$H/A/dir/d" -a -f "$H/B/dir/d"
check "a new global exclusion fills no trash" nothing_trashed
: > "$H/.config/syncman/exclude"; pass; rm "$H/A/save"; pass
check "included again: its deletion syncs again" test ! -e "$H/B/save"
done_with

setup "DELETES=on"
echo s > "$H/A/save"; echo k > "$H/A/keep"; pass
echo save > "$H/A/.syncman-ignore"; pass; pass
check "a new .syncman-ignore deletes nothing" test -f "$H/A/save" -a -f "$H/B/save"
check "a new .syncman-ignore fills no trash" nothing_trashed
done_with

# ── a side that cannot be read completely ───────────────────────────────────
setup "DELETES=on"
mkdir "$H/A/d"; echo 1 > "$H/A/d/f"; echo k > "$H/A/keep"; echo g > "$H/A/gone"; pass
cp "$H/.local/state/syncman/t/"*.paths "$H/state"
# an rsync whose scan of A misses the folder and says so, as with a disk that fails
mkdir "$H/stub"; REAL="$(command -v rsync)"
cat > "$H/stub/rsync" <<EOF
#!/usr/bin/env bash
if [[ " \$* " == *" -n "* && "\$*" == *"$H/A/ "* ]]; then "$REAL" "\$@" | grep -v '^d/'; exit 23; fi
exec "$REAL" "\$@"
EOF
chmod +x "$H/stub/rsync"; rm "$H/A/gone"
PATH="$H/stub:$PATH" pass
check "a scan that failed deletes nothing" test -f "$H/B/d/f" -a -f "$H/B/gone"
check "a scan that failed is named in the log" grep -q "could not read everything" "$H/log"
check "a scan that failed keeps the last state" cmp -s "$H/state" "$(echo "$H/.local/state/syncman/t/"*.paths)"
done_with

# ── a file that became a folder ─────────────────────────────────────────────
setup "DELETES=on"
echo old > "$H/A/x"; echo k > "$H/A/keep"; pass
rm "$H/A/x"; mkdir "$H/A/x"; echo new > "$H/A/x/f"; pass
check "a file that became a folder: the folder arrives" test -f "$H/B/x/f"
check "a file that became a folder: the old file is in the trash" trashed x
done_with

# ── changed on both sides ───────────────────────────────────────────────────
for d in off on; do
    setup "DELETES=$d"
    echo first > "$H/A/f"; echo one > "$H/A/one"; pass
    sleep 1; echo "from B, older" > "$H/B/f"; sleep 1; echo "from A, newer" > "$H/A/f"; echo two > "$H/A/one"; pass
    check "both sides changed ($d): the newer one wins" grep -qx "from A, newer" "$H/B/f"
    check "both sides changed ($d): the older one is in the trash" grep -rqx "from B, older" "$H/.local/share/syncman/trash"
    check "only one side changed ($d): nothing is kept" eval '! trashed one'
    done_with
done
setup
mkdir "$H/B"; echo "from B" > "$H/B/f"; touch -d '2020-01-01' "$H/B/f"; echo "from A" > "$H/A/f"
echo same > "$H/A/s"; cp "$H/A/s" "$H/B/s"; touch -d '2020-01-01' "$H/B/s"; pass
check "two folders that differ before the first pass: the older file is kept" grep -rqx "from B" "$H/.local/share/syncman/trash"
check "alike but for the date: nothing is kept" eval '! trashed s'
done_with

# ── a change the date does not show ─────────────────────────────────────────
setup "DELETES=on"
echo aaaa > "$H/A/f"; echo k > "$H/A/keep"; echo g > "$H/A/gone"; pass
t="$(stat -c %y "$H/B/f")"; echo bbbb > "$H/B/f"; touch -d "$t" "$H/B/f"; rm "$H/A/f" "$H/A/gone"; pass
check "same size, same date, other contents: it is kept, not deleted" grep -qx bbbb "$H/A/f"
check "and what did not change is still deleted" test ! -e "$H/B/gone"
done_with
setup "DELETES=on"
echo a > "$H/A/f"; echo k > "$H/A/keep"; pass
echo imported > "$H/B/f"; touch -d '2001-01-01' "$H/B/f"; rm "$H/A/f"; pass
check "an import that keeps its old date is a change" grep -qx imported "$H/A/f"
done_with

# state of a release before 0.7.0: names and one time, nothing to compare with
setup "DELETES=on"
echo a > "$H/A/f"; echo k > "$H/A/keep"; pass
st="$(echo "$H/.local/state/syncman/t/"*.paths)"; mv "$st" "${st%.paths}.list"; rm -f "${st%.paths}".[ab]; date +%s > "${st%.paths}.stamp"; rm "$H/A/f"; pass
check "the first pass after the update deletes nothing" test -f "$H/A/f" -a -f "$H/B/f"
done_with

# ── pairs that cannot work ──────────────────────────────────────────────────
setup
# shellcheck disable=SC2088
printf '~/A :: ~/A/inside\n~/C :: ~/D\n' > "$H/.config/syncman/jobs/t.job"
mkdir "$H/C"; echo c > "$H/C/c"; echo a > "$H/A/a"; pass; rc=$?
check "a folder inside the other is not a pair" test ! -e "$H/A/inside" -a "$rc" -ne 0
check "a pair that fails does not stop the next one" test -f "$H/D/c"
done_with
setup
echo a > "$H/A/a"; pass; mv "$H/B" "$H/B.unmounted"; pass; rc=$?
check "a second folder that went away is not created again" test ! -e "$H/B" -a "$rc" -ne 0
mv "$H/B.unmounted" "$H/B"; echo b > "$H/A/b"; pass
check "and syncs again when it is back" test -f "$H/B/b"
done_with

# ── two passes at once ──────────────────────────────────────────────────────
setup
mkdir "$H/stub"; REAL="$(command -v rsync)"
cat > "$H/stub/rsync" <<EOF
#!/usr/bin/env bash
mkdir "$H/busy" 2>/dev/null || echo overlap >> "$H/overlap"
"$REAL" "\$@"; rc=\$?; sleep 0.1; rmdir "$H/busy" 2>/dev/null; exit \$rc
EOF
chmod +x "$H/stub/rsync"; echo a > "$H/A/a"
( PATH="$H/stub:$PATH" pass ) & PATH="$H/stub:$PATH" pass; wait
check "Sync Now beside a running pass waits for it" test ! -e "$H/overlap" -a -f "$H/B/a"
done_with

# ── the command: jobs, all, and what it says ────────────────────────────────
setup
mkdir "$H/stub"; cp "$SYNCJOB" "$H/stub/syncjob"
cat > "$H/stub/systemctl" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$H/calls"
[[ "\$*" == *is-active* ]] && { [[ -e "$H/stuck" ]] && echo active || echo inactive; }
exit 0
EOF
chmod +x "$H/stub/"*
cli() { HOME="$H" XDG_CONFIG_HOME='' XDG_DATA_HOME='' XDG_STATE_HOME='' PATH="$H/stub:$PATH" bash "$PWD/bin/syncman" "$@" >"$H/log" 2>&1; }
check "stop without a job asks which one" eval '! cli stop && [[ ! -e "$H/calls" ]]'
check "'all' cannot be a job" eval '! cli add all && ! cli add -x'
check "stop says it when the job stopped" cli stop t
touch "$H/stuck"; check "stop fails when the job goes on" eval '! cli stop t'
check "sync fails when a pair was skipped" eval 'rm -rf "$H/A"; ! cli sync t'
done_with

echo
if (( fails )); then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
