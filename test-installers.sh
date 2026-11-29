#!/usr/bin/env bash
#=============================================================================
# GigaHack MV/MZ — installer test suite
#-----------------------------------------------------------------------------
# The installer edits somebody else's js/plugins.js. If it gets that wrong the
# symptom is a red screen on next launch, or — worse, because it is silent —
# a game that boots normally with the menu simply absent. So every case gets a
# check, and the resulting file is PARSED, not merely grepped.
#
# Run: ./test-installers.sh
#=============================================================================
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALLER="$HERE/install/gigahack-install.sh"
BED="${TMPDIR:-/tmp}/gigahack-installer-tests.$$"
PASS=0; FAIL=0

# The number of modules is the manifest's business, not this script's. It was a
# literal 26 in seven places here and three more in the browser suite, and every
# one of them was somewhere a newly added module could be quietly missing from
# without a single check going red. Counted with grep rather than a JSON parser,
# because macOS ships neither jq nor python by default.
N_MODULES="$(grep -c '"name": *"GigaHack_' "$HERE/gigahack/manifest.json")"
[ "${N_MODULES:-0}" -gt 0 ] || { echo "cannot read the module list from gigahack/manifest.json" >&2; exit 2; }

pass() { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; [ $# -gt 1 ] && printf '        %s\n' "$2"; }
check(){ if [ "$1" = 1 ]; then pass "$2"; else fail "$2" "${3:-}"; fi; }

cleanup() { rm -rf "$BED"; }
trap cleanup EXIT

#-----------------------------------------------------------------------------
# Fixtures — one per plugins.js shape seen in the wild.
#-----------------------------------------------------------------------------
mkgame() { # mkgame <dir> <MV|MZ> <plugins.js body>
	mkdir -p "$1/js/plugins" "$1/data"
	: > "$1/index.html"
	if [ "$2" = MZ ]; then : > "$1/js/rmmz_core.js"; else : > "$1/js/rpg_core.js"; fi
	printf '%s' "$3" > "$1/js/plugins.js"
}

build_bed() {
	rm -rf "$BED"; mkdir -p "$BED"
	mkgame "$BED/pretty-mz" MZ 'var $plugins =
[
{"name":"AlphaPlugin","status":true,"description":"","parameters":{}},
{"name":"BetaPlugin","status":false,"description":"","parameters":{}}
];
'
	mkgame "$BED/empty-mv" MV 'var $plugins = [];
'
	mkgame "$BED/trailing-comma" MV 'var $plugins = [
{"name":"AlphaPlugin","status":true,"description":"","parameters":{}},
];
'
	mkgame "$BED/minified" MZ 'var $plugins=[{"name":"A","status":true,"description":"","parameters":{}},{"name":"B","status":true,"description":"","parameters":{}}];'
	mkgame "$BED/crlf" MZ "$(printf 'var $plugins = [\r\n{"name":"A","status":true,"description":"","parameters":{}}\r\n];\r\n')"
	mkgame "$BED/no-final-newline" MV 'var $plugins = [
{"name":"A","status":true,"description":"","parameters":{}}
];'
	mkdir -p "$BED/deploy/www"; mkgame "$BED/deploy/www" MV 'var $plugins = [
{"name":"A","status":true,"description":"","parameters":{}}
];
'
	mkdir -p "$BED/Bundle.app/Contents/Resources/app.nw"
	mkgame "$BED/Bundle.app/Contents/Resources/app.nw" MV 'var $plugins = [
{"name":"A","status":true,"description":"","parameters":{}}
];
'
	# Not a game: js/ but no index.html.
	mkdir -p "$BED/notagame/js/plugins"; : > "$BED/notagame/js/plugins.js"
	# A game whose engine cannot be identified.
	mkdir -p "$BED/noengine/js/plugins"; : > "$BED/noengine/index.html"
	printf 'var $plugins = [];' > "$BED/noengine/js/plugins.js"
}

# Parse the produced plugins.js the way the engine does, and report the array.
parse() { # parse <plugins.js path> -> prints JSON array or exits nonzero
	node -e '
		var fs = require("fs");
		var src = fs.readFileSync(process.argv[1], "utf8");
		var $plugins;
		// Same evaluation the engine performs: a plain script defining a var.
		(0, eval)(src + ";;");
		if (typeof $plugins === "undefined") { console.error("no $plugins"); process.exit(2); }
		process.stdout.write(JSON.stringify($plugins));
	' "$1"
}

count_gh() { parse "$1" | node -e '
	var d=""; process.stdin.on("data",c=>d+=c).on("end",()=>{
		var a=JSON.parse(d);
		console.log(a.filter(p=>/^GigaHack_/.test(p.name)).length);
	});'; }

last_is_gh() { parse "$1" | node -e '
	var d=""; process.stdin.on("data",c=>d+=c).on("end",()=>{
		var a=JSON.parse(d);
		console.log(a.length && /^GigaHack_/.test(a[a.length-1].name) ? 1 : 0);
	});'; }

first_is_original() { parse "$1" | node -e '
	var d=""; process.stdin.on("data",c=>d+=c).on("end",()=>{
		var a=JSON.parse(d);
		console.log(a.length && !/^GigaHack_/.test(a[0].name) ? 1 : 0);
	});'; }

order_ok() { parse "$1" | node -e '
	var d=""; process.stdin.on("data",c=>d+=c).on("end",()=>{
		var a=JSON.parse(d).filter(p=>/^GigaHack_/.test(p.name)).map(p=>p.name);
		// Load order is significant. Core must be first and Boot last, or
		// nothing works and alphabetical order would put Boot before Core.
		console.log(a[0]==="GigaHack_Core" && a[a.length-1]==="GigaHack_Boot" ? 1 : 0);
	});'; }

#=============================================================================
echo "GigaHack installer tests"
echo

[ -x "$INSTALLER" ] || { echo "installer not found or not executable: $INSTALLER"; exit 1; }
command -v node >/dev/null || { echo "node is required to parse the produced plugins.js"; exit 1; }

#-----------------------------------------------------------------------------
echo "-- install into every plugins.js shape"
build_bed
for g in pretty-mz empty-mv trailing-comma minified crlf no-final-newline \
         deploy/www Bundle.app/Contents/Resources/app.nw; do
	d="$BED/$g"
	out="$("$INSTALLER" "$d" 2>&1)"
	rc=$?
	label="${g%%/*}"
	check "$([ $rc -eq 0 ] && echo 1 || echo 0)" "$label: installer exits 0" "$out"
	if parse "$d/js/plugins.js" >/dev/null 2>&1; then
		pass "$label: the rewritten plugins.js still parses as JavaScript"
	else
		fail "$label: the rewritten plugins.js does NOT parse" "$(head -c 300 "$d/js/plugins.js")"
	fi
	check "$([ "$(count_gh "$d/js/plugins.js")" = "$N_MODULES" ] && echo 1 || echo 0)" "$label: all $N_MODULES modules are listed"
	check "$(last_is_gh "$d/js/plugins.js")" "$label: GigaHack is last, so its hooks are outermost"
	check "$(order_ok "$d/js/plugins.js")" "$label: Core is first and Boot is last within the block"
	check "$([ -f "$d/js/plugins.js.gigahack-backup" ] && echo 1 || echo 0)" "$label: the original plugins.js was backed up"
	n=$(ls "$d/js/plugins"/GigaHack_*.js 2>/dev/null | wc -l | tr -d ' ')
	check "$([ "$n" = "$N_MODULES" ] && echo 1 || echo 0)" "$label: $N_MODULES module files were copied"
	bad=$(find "$d/js/plugins" -name 'GigaHack_*.js' ! -perm -044 2>/dev/null | wc -l | tr -d ' ')
	check "$([ "$bad" = 0 ] && echo 1 || echo 0)" "$label: every module is world-readable (a file the game cannot read is invisible, not broken)"
done

# The pre-existing plugins must survive, in their original order.
check "$(first_is_original "$BED/pretty-mz/js/plugins.js")" "the game's own plugins still come first"
n=$(parse "$BED/pretty-mz/js/plugins.js" | node -e 'var d="";process.stdin.on("data",c=>d+=c).on("end",()=>{var a=JSON.parse(d);console.log(a.filter(p=>!/^GigaHack_/.test(p.name)).length)})')
check "$([ "$n" = 2 ] && echo 1 || echo 0)" "both of the game's own entries survived, including the disabled one"
st=$(parse "$BED/pretty-mz/js/plugins.js" | node -e 'var d="";process.stdin.on("data",c=>d+=c).on("end",()=>{var a=JSON.parse(d);var b=a.find(p=>p.name==="BetaPlugin");console.log(b&&b.status===false?1:0)})')
check "$st" "a disabled plugin stays disabled"

echo
#-----------------------------------------------------------------------------
echo "-- idempotence: installing twice must not duplicate"
"$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1
"$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1
check "$([ "$(count_gh "$BED/pretty-mz/js/plugins.js")" = "$N_MODULES" ] && echo 1 || echo 0)" "three installs still leave exactly $N_MODULES entries"
check "$(last_is_gh "$BED/pretty-mz/js/plugins.js")" "still last after reinstalling"
orig=$(parse "$BED/pretty-mz/js/plugins.js" | node -e '
	var d=""; process.stdin.on("data",function(c){d+=c}).on("end",function(){
		var a=JSON.parse(d);
		console.log(a.filter(function(p){ return p && p.name==="AlphaPlugin" }).length);
	});')
check "$([ "$orig" = 1 ] && echo 1 || echo 0)" "the game's own plugin was not duplicated either" "found $orig copies"

# A hole in the array is the failure mode that reads as fine in a diff:
# `[{"A"},,{"B"}]` is legal, $plugins[1] is undefined, and PluginManager
# throws on plugin.name during boot. Assert there are none.
holes=$(parse "$BED/pretty-mz/js/plugins.js" | node -e '
	var d=""; process.stdin.on("data",function(c){d+=c}).on("end",function(){
		var a=JSON.parse(d);
		console.log(a.filter(function(p){ return !p || !p.name }).length);
	});')
check "$([ "$holes" = 0 ] && echo 1 || echo 0)" "the array has no holes after repeated installs" "found $holes"

echo
#-----------------------------------------------------------------------------
echo "-- the backup is the file as the GAME shipped it, not as we left it"
b="$BED/pretty-mz/js/plugins.js.gigahack-backup"
check "$(grep -c 'GigaHack' "$b" | grep -q '^0$' && echo 1 || echo 0)" "the backup contains no GigaHack entries after three installs"

echo
#-----------------------------------------------------------------------------
echo "-- uninstall restores the original byte for byte"
build_bed
cp "$BED/pretty-mz/js/plugins.js" "$BED/pristine.js"
"$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1
"$INSTALLER" --uninstall "$BED/pretty-mz" >/dev/null 2>&1
if cmp -s "$BED/pristine.js" "$BED/pretty-mz/js/plugins.js"; then
	pass "plugins.js is byte-identical to the original after uninstall"
else
	fail "plugins.js differs after uninstall" "$(diff "$BED/pristine.js" "$BED/pretty-mz/js/plugins.js" | head -5)"
fi
n=$(ls "$BED/pretty-mz/js/plugins"/GigaHack_*.js 2>/dev/null | wc -l | tr -d ' ')
check "$([ "$n" = 0 ] && echo 1 || echo 0)" "every module file was removed"
check "$([ ! -f "$BED/pretty-mz/js/plugins.js.gigahack-backup" ] && echo 1 || echo 0)" "the backup was consumed, not left behind"

echo
#-----------------------------------------------------------------------------
echo "-- uninstall with the backup deleted still leaves valid JavaScript"
build_bed
"$INSTALLER" "$BED/minified" >/dev/null 2>&1
rm -f "$BED/minified/js/plugins.js.gigahack-backup"
"$INSTALLER" --uninstall "$BED/minified" >/dev/null 2>&1
if parse "$BED/minified/js/plugins.js" >/dev/null 2>&1; then
	pass "plugins.js still parses after a backup-less uninstall"
else
	fail "plugins.js does not parse after a backup-less uninstall" "$(cat "$BED/minified/js/plugins.js")"
fi
check "$([ "$(count_gh "$BED/minified/js/plugins.js")" = 0 ] && echo 1 || echo 0)" "no GigaHack entries remain"
n=$(parse "$BED/minified/js/plugins.js" | node -e 'var d="";process.stdin.on("data",c=>d+=c).on("end",()=>{console.log(JSON.parse(d).length)})')
check "$([ "$n" = 2 ] && echo 1 || echo 0)" "the game's own two plugins survived"

echo
#-----------------------------------------------------------------------------
echo "-- verify catches the states that matter"
build_bed
"$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1
"$INSTALLER" --verify "$BED/pretty-mz" >/dev/null 2>&1
check "$([ $? -eq 0 ] && echo 1 || echo 0)" "a good install verifies clean"

# A module file the game cannot read. This is the failure with no symptom:
# existsSync needs only directory permission, so presence, size and checksum
# all report fine while every read fails and the module silently is not there.
chmod 000 "$BED/pretty-mz/js/plugins/GigaHack_Vars.js"
out=$("$INSTALLER" --verify "$BED/pretty-mz" 2>&1); rc=$?
if [ "$(id -u)" = 0 ]; then
	printf '  SKIP  unreadable-file detection (running as root, which can read anything)\n'
else
	check "$([ $rc -ne 0 ] && echo 1 || echo 0)" "verify fails when a module is present but unreadable"
	check "$(echo "$out" | grep -qi 'NOT READABLE' && echo 1 || echo 0)" "...and says so in those words"
	check "$(echo "$out" | grep -q 'chmod 644' && echo 1 || echo 0)" "...and names the command that fixes it"
fi
chmod 644 "$BED/pretty-mz/js/plugins/GigaHack_Vars.js"

# A missing module.
rm -f "$BED/pretty-mz/js/plugins/GigaHack_Forge.js"
out=$("$INSTALLER" --verify "$BED/pretty-mz" 2>&1); rc=$?
check "$([ $rc -ne 0 ] && echo 1 || echo 0)" "verify fails when a module file is missing"
check "$(echo "$out" | grep -q 'GigaHack_Forge' && echo 1 || echo 0)" "...and names which one"

# A game update that appended its own plugin after ours — the case where the
# mod is installed, loads, and is silently no longer outermost.
build_bed
"$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1
node -e '
	var fs=require("fs"), p=process.argv[1], s=fs.readFileSync(p,"utf8");
	var i=s.lastIndexOf("]");
	fs.writeFileSync(p, s.slice(0,i)+",\n{\"name\":\"LatePlugin\",\"status\":true,\"description\":\"\",\"parameters\":{}}\n"+s.slice(i));
' "$BED/pretty-mz/js/plugins.js"
out=$("$INSTALLER" --verify "$BED/pretty-mz" 2>&1); rc=$?
check "$([ $rc -ne 0 ] && echo 1 || echo 0)" "verify fails when a plugin was appended after GigaHack"
check "$(echo "$out" | grep -qi 'NOT LAST' && echo 1 || echo 0)" "...and says GigaHack is not last"
"$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1
check "$(last_is_gh "$BED/pretty-mz/js/plugins.js")" "re-running the installer puts GigaHack back at the end"
n=$(parse "$BED/pretty-mz/js/plugins.js" | node -e 'var d="";process.stdin.on("data",c=>d+=c).on("end",()=>{var a=JSON.parse(d);console.log(a.filter(p=>p.name==="LatePlugin").length)})')
check "$([ "$n" = 1 ] && echo 1 || echo 0)" "...without losing the plugin that had been appended"

# A game update that replaced plugins.js wholesale — GigaHack's entries gone,
# its module files still on disk.
build_bed
"$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1
printf 'var $plugins = [\n{"name":"AlphaPlugin","status":true,"description":"","parameters":{}}\n];\n' > "$BED/pretty-mz/js/plugins.js"
out=$("$INSTALLER" --verify "$BED/pretty-mz" 2>&1); rc=$?
check "$([ $rc -ne 0 ] && echo 1 || echo 0)" "verify fails when a game update replaced plugins.js"
check "$(echo "$out" | grep -qi 'does not list GigaHack' && echo 1 || echo 0)" "...and says the entries are gone"
check "$(echo "$out" | grep -qi 're-run this installer' && echo 1 || echo 0)" "...and names the fix"

echo
#-----------------------------------------------------------------------------
echo "-- refusals"
build_bed
out=$("$INSTALLER" "$BED/notagame" 2>&1); rc=$?
check "$([ $rc -ne 0 ] && echo 1 || echo 0)" "a folder that is not a game is refused"
check "$(echo "$out" | grep -qi 'index.html' && echo 1 || echo 0)" "...and says what it expected to find"

out=$("$INSTALLER" "$BED/noengine" 2>&1); rc=$?
check "$(echo "$out" | grep -qi 'does not look like an MV or MZ game' && echo 1 || echo 0)" "a game with no recognisable engine core is refused by name"

# Read-only install (Steam-style). Root ignores permissions, so skip there.
build_bed
if [ "$(id -u)" != 0 ]; then
	chmod a-w "$BED/empty-mv/js/plugins.js" "$BED/empty-mv/js/plugins"
	out=$("$INSTALLER" "$BED/empty-mv" 2>&1); rc=$?
	check "$([ $rc -ne 0 ] && echo 1 || echo 0)" "a read-only game folder is refused rather than half-installed"
	check "$(echo "$out" | grep -qi 'not writable' && echo 1 || echo 0)" "...and says which permission is missing"
	chmod u+w "$BED/empty-mv/js/plugins.js" "$BED/empty-mv/js/plugins"
else
	printf '  SKIP  read-only detection (running as root, which can write anything)\n'
fi

echo
#-----------------------------------------------------------------------------
echo "-- dry run changes nothing"
build_bed
before=$(cksum < "$BED/pretty-mz/js/plugins.js")
"$INSTALLER" --dry-run "$BED/pretty-mz" >/dev/null 2>&1
after=$(cksum < "$BED/pretty-mz/js/plugins.js")
check "$([ "$before" = "$after" ] && echo 1 || echo 0)" "--dry-run leaves plugins.js untouched"
n=$(ls "$BED/pretty-mz/js/plugins"/GigaHack_*.js 2>/dev/null | wc -l | tr -d ' ')
check "$([ "$n" = 0 ] && echo 1 || echo 0)" "--dry-run copies no module files"

echo
#-----------------------------------------------------------------------------
# A run that is killed between writing a temp file and cleaning it up used to
# leave it in somebody's game folder, and nothing ever looked. A 137KB
# plugins.js.gigahack-tmp10 and three empty .err files sat in a real game for
# three weeks before anybody noticed, because PluginManager reads plugins.js
# and nothing else, so the game behaved perfectly the whole time.
echo "-- leftovers from an interrupted run"
build_bed
"$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1
n=$(ls "$BED/pretty-mz/js/"plugins.js.gigahack-tmp* "$BED/pretty-mz/js/"plugins.js.gigahack-ent* \
       "$BED/pretty-mz/js/"plugins.js.gigahack-strip* 2>/dev/null | wc -l | tr -d ' ')
check "$([ "$n" = 0 ] && echo 1 || echo 0)" "a completed install leaves no temp files behind" "found $n"

"$INSTALLER" --dry-run "$BED/pretty-mz" >/dev/null 2>&1
n=$(ls "$BED/pretty-mz/js/"plugins.js.gigahack-tmp* 2>/dev/null | wc -l | tr -d ' ')
check "$([ "$n" = 0 ] && echo 1 || echo 0)" "a dry run leaves no temp files behind either" "found $n"

# Plant the exact litter the real game had, and ask the installer about it.
: > "$BED/pretty-mz/js/plugins.js.gigahack-tmp10"
: > "$BED/pretty-mz/js/plugins.js.gigahack-tmp10.err"
: > "$BED/pretty-mz/js/plugins.js.gigahack-ent7"
out=$("$INSTALLER" --verify "$BED/pretty-mz" 2>&1); rc=$?
check "$([ $rc -eq 0 ] && echo 1 || echo 0)" "leftovers do not make a good install verify as broken"
check "$(echo "$out" | grep -qi 'leftover' && echo 1 || echo 0)" "verify says the leftovers are there"
check "$(echo "$out" | grep -q 'gigahack-tmp10' && echo 1 || echo 0)" "...and names each one"
check "$(echo "$out" | grep -qi 'uninstall' && echo 1 || echo 0)" "...and names the command that removes them"

"$INSTALLER" --uninstall "$BED/pretty-mz" >/dev/null 2>&1
n=$(ls "$BED/pretty-mz/js/"plugins.js.gigahack-* 2>/dev/null | wc -l | tr -d ' ')
check "$([ "$n" = 0 ] && echo 1 || echo 0)" "uninstall takes the leftovers with it" "found $n"

# The interrupt itself cannot be staged reliably from a test — the window is a
# few milliseconds wide — so the guard is checked statically, the same way
# `awk -v` is. A trap that covers EXIT only would not survive the case that
# produced the litter: the run was killed, not returned from.
check "$(grep -q '^trap cleanup_tmps EXIT' "$INSTALLER" && grep -q "^trap 'cleanup_tmps; exit [0-9]*' INT" "$INSTALLER" && grep -q "^trap 'cleanup_tmps; exit [0-9]*' TERM" "$INSTALLER" && echo 1 || echo 0)" \
      "the installer traps INT and TERM, not only EXIT, so a killed run cleans up after itself"

# A trap that only cleans up RETURNS, and the shell carries on with the next
# command — Ctrl-C deleted the temp files and went on installing. Staged for
# real: an awk that takes two seconds holds the installer inside its
# plugins.js rewrite, the installer alone is sent TERM, and nothing after the
# signal may run — no summary line, and no temp file left behind.
build_bed
SIGSHIM="$BED/sigshim"
mkdir -p "$SIGSHIM"
printf '#!/bin/sh\nsleep 2\nexec %s "$@"\n' "$(command -v awk)" > "$SIGSHIM/awk"
chmod +x "$SIGSHIM/awk"
PATH="$SIGSHIM:$PATH" "$INSTALLER" "$BED/pretty-mz" > "$BED/sig.out" 2>&1 &
sigpid=$!
sleep 1
kill -TERM "$sigpid" 2>/dev/null
wait "$sigpid"; sigrc=$?
sleep 2   # let the orphaned slow awk finish before the bed is rebuilt
n=$(ls "$BED/pretty-mz/js/"plugins.js.gigahack-tmp* "$BED/pretty-mz/js/"plugins.js.gigahack-ent* \
       "$BED/pretty-mz/js/"plugins.js.gigahack-strip* 2>/dev/null | wc -l | tr -d ' ')
check "$([ "$sigrc" -ne 0 ] && ! grep -q '^install: ' "$BED/sig.out" && [ "$n" = 0 ] && echo 1 || echo 0)" \
      "a TERM stops the installer and cleans up — it does not carry on to the summary" \
      "rc=$sigrc leftovers=$n $(tr '\n' ' ' < "$BED/sig.out" | cut -c1-200)"
rm -rf "$SIGSHIM"

echo
#-----------------------------------------------------------------------------
# On macOS most game folders have spaces in their names ("A New Dawn 5.3.2 mac"),
# and the default IFS splits on them: one target becomes three, each reported as
# "not a game folder" while the real one is never tried. The user sees three
# confident refusals and no install. Caught on the first real device run.
echo "-- a game folder with spaces in its name"
build_bed
mkgame "$BED/My Game 1.2 mac" MV 'var $plugins = [
{"name":"AlphaPlugin","status":true,"description":"","parameters":{}}
];
'
out=$("$INSTALLER" "$BED/My Game 1.2 mac" 2>&1); rc=$?
check "$([ $rc -eq 0 ] && echo 1 || echo 0)" "a path with spaces installs" "$out"
check "$([ "$(count_gh "$BED/My Game 1.2 mac/js/plugins.js")" = "$N_MODULES" ] && echo 1 || echo 0)" "...with all $N_MODULES modules"
check "$(echo "$out" | grep -qc 'not an RPG Maker' && echo 0 || echo 1)" "...and is not reported as three separate non-games"
out=$("$INSTALLER" --verify "$BED/My Game 1.2 mac" 2>&1); rc=$?
check "$([ $rc -eq 0 ] && echo 1 || echo 0)" "...and verifies clean"
out=$("$INSTALLER" --uninstall "$BED/My Game 1.2 mac" 2>&1)
check "$([ "$(count_gh "$BED/My Game 1.2 mac/js/plugins.js")" = 0 ] && echo 1 || echo 0)" "...and uninstalls"

echo
#-----------------------------------------------------------------------------
# DLsite releases are named "[RJ01234567] Title", and a bracket is a glob
# character to every tool that expands one. The shell installer's unquoted
# loops would match it as a one-character class; PowerShell's -Path did, and
# reported the folder as not a game.
echo "-- a game folder with brackets in its name"
build_bed
BR="$BED/[RJ01234567] Some Game"
mkgame "$BR" MZ 'var $plugins = [
{"name":"AlphaPlugin","status":true,"description":"","parameters":{}}
];
'
# A decoy the bracket class WOULD match if it were expanded as a glob.
mkdir -p "$BED/R Some Game"
out=$("$INSTALLER" "$BR" 2>&1); rc=$?
check "$([ $rc -eq 0 ] && echo 1 || echo 0)" "a path with brackets installs" "$out"
check "$([ "$(count_gh "$BR/js/plugins.js")" = "$N_MODULES" ] && echo 1 || echo 0)" "...with all $N_MODULES modules"
out=$("$INSTALLER" --verify "$BR" 2>&1); rc=$?
check "$([ $rc -eq 0 ] && echo 1 || echo 0)" "...and verifies clean" "$out"
"$INSTALLER" --uninstall "$BR" >/dev/null 2>&1
check "$([ "$(count_gh "$BR/js/plugins.js")" = 0 ] && [ ! -f "$BR/js/plugins.js.gigahack-backup" ] && echo 1 || echo 0)" "...and uninstalls"

echo
#-----------------------------------------------------------------------------
# The restore is the step that can fail — a backup or a plugins.js left owned
# by root by a sudo install. It used to delete the modules first and then the
# backup whatever the restore did, leaving a plugins.js that listed files that
# no longer existed (a red screen on launch) and no copy of the original.
echo "-- uninstall when the restore cannot be made"
build_bed
"$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1
if [ "$(id -u)" != 0 ]; then
	chmod 000 "$BED/pretty-mz/js/plugins.js.gigahack-backup"
	out=$("$INSTALLER" --uninstall "$BED/pretty-mz" 2>&1); rc=$?
	chmod 644 "$BED/pretty-mz/js/plugins.js.gigahack-backup"
	check "$([ $rc -ne 0 ] && echo 1 || echo 0)" "uninstall fails when the backup cannot be copied back" "$out"
	check "$([ -f "$BED/pretty-mz/js/plugins.js.gigahack-backup" ] && echo 1 || echo 0)" "...and keeps the backup"
	n=$(ls "$BED/pretty-mz/js/plugins"/GigaHack_*.js 2>/dev/null | wc -l | tr -d ' ')
	check "$([ "$n" = "$N_MODULES" ] && [ "$(count_gh "$BED/pretty-mz/js/plugins.js")" = "$N_MODULES" ] && echo 1 || echo 0)" \
	      "...and removes no module file, so plugins.js still names files that exist" "modules=$n"
	check "$(echo "$out" | grep -qi 'nothing was removed' && echo 1 || echo 0)" "...and says nothing was removed"
	"$INSTALLER" --uninstall "$BED/pretty-mz" >/dev/null 2>&1
	check "$([ "$(count_gh "$BED/pretty-mz/js/plugins.js")" = 0 ] && echo 1 || echo 0)" "...and a retry once it is readable again succeeds"
else
	printf '  SKIP  restore-failure handling (running as root, which can read anything)\n'
fi

echo
#-----------------------------------------------------------------------------
# A game update replaces plugins.js wholesale. The backup taken at the first
# install is then the plugin list from BEFORE the update, and an uninstall that
# restored it would drop what the update added.
echo "-- a game update between installs"
build_bed
"$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1
printf 'var $plugins = [\n{"name":"AlphaPlugin","status":true,"description":"","parameters":{}},\n{"name":"NewInUpdate","status":true,"description":"","parameters":{}}\n];\n' > "$BED/pretty-mz/js/plugins.js"
cp "$BED/pretty-mz/js/plugins.js" "$BED/updated.js"
out=$("$INSTALLER" "$BED/pretty-mz" 2>&1)
check "$(echo "$out" | grep -qi 'backup refreshed' && echo 1 || echo 0)" "reinstalling after an update refreshes the backup, and says so" "$out"
"$INSTALLER" --uninstall "$BED/pretty-mz" >/dev/null 2>&1
if cmp -s "$BED/updated.js" "$BED/pretty-mz/js/plugins.js"; then
	pass "...so uninstall puts back the updated plugins.js, not the one from before the update"
else
	fail "...uninstall put back a stale plugins.js" "$(diff "$BED/updated.js" "$BED/pretty-mz/js/plugins.js" | head -5)"
fi

echo
#-----------------------------------------------------------------------------
# Choosing the games. Discovery used to install into every game it found with
# no question asked; now it lists them and the player ticks. --pick forces the
# question without a terminal, so the answers can be piped in here.
echo "-- choosing which games (--pick)"
PB="$BED/pick"
rm -rf "$PB"; mkdir -p "$PB"
mkgame "$PB/a-one" MV 'var $plugins = [];
'
mkgame "$PB/b-two" MZ 'var $plugins = [];
'
mkgame "$PB/c-three" MZ 'var $plugins = [];
'
mkgame "$PB/d-none" X 'var $plugins = [];
'
rm -f "$PB/d-none/js/rpg_core.js"
printf '{"gameTitle":"%s","locale":"ja_JP"}' 'ルナと色欲の孤島' > "$PB/b-two/data/System.json"
has_gh() { grep -q '// >>> GigaHack' "$1/js/plugins.js" 2>/dev/null && echo 1 || echo 0; }

out=$(printf '2\n\n' | "$INSTALLER" --pick "$PB" 2>&1); rc=$?
check "$([ $rc -eq 0 ] && [ "$(has_gh "$PB/a-one")$(has_gh "$PB/b-two")$(has_gh "$PB/c-three")" = 101 ] && echo 1 || echo 0)" \
	"untick game 2, Enter: games 1 and 3 get it and game 2 does not" "rc=$rc; $out"
check "$(echo "$out" | grep -q 'ルナと色欲の孤島' && echo 1 || echo 0)" "the list names a game by its gameTitle, in any script" "$out"
check "$(echo "$out" | grep -q '\[-\].*not an MV or MZ' && echo 1 || echo 0)" "a folder with no engine is listed but cannot be ticked, with the reason" "$out"

out=$(printf '\n' | "$INSTALLER" --pick "$PB" 2>&1)
check "$(echo "$out" | grep -q '\[ \].*up to date' && echo "$out" | grep -q '\[x\].*not installed' && echo 1 || echo 0)" \
	"on the next run, games already up to date start unticked and the rest ticked" "$out"
check "$([ "$(has_gh "$PB/b-two")" = 1 ] && echo 1 || echo 0)" "...and Enter installs the ticked one" "$out"

cp "$PB/a-one/js/plugins.js" "$BED/pick-before.js"
out=$(printf -- '-\n+1 -2\nx 9 4\nq\n' | "$INSTALLER" --pick "$PB" 2>&1); rc=$?
check "$(echo "$out" | grep -q 'not understood: x 9' && echo "$out" | grep -q 'cannot be ticked: 4' && echo 1 || echo 0)" \
	"an answer it cannot use is named, and a locked row says it is locked" "$out"
check "$([ $rc -eq 0 ] && cmp -s "$BED/pick-before.js" "$PB/a-one/js/plugins.js" && echo "$out" | grep -q 'Nothing was changed' && echo 1 || echo 0)" \
	"q quits with nothing changed" "rc=$rc"

out=$("$INSTALLER" --pick "$PB" </dev/null 2>&1); rc=$?
check "$([ $rc -eq 0 ] && echo "$out" | grep -q 'No answer' && echo 1 || echo 0)" "closed input is a cancel, not a yes" "$out"

out=$(printf -- '-\n+2-3\n\n' | "$INSTALLER" --uninstall --pick "$PB" 2>&1); rc=$?
check "$([ $rc -eq 0 ] && [ "$(has_gh "$PB/a-one")$(has_gh "$PB/b-two")$(has_gh "$PB/c-three")" = 100 ] && echo 1 || echo 0)" \
	"uninstall asks too: '-' then '+2-3' removes it from games 2 and 3 only" "rc=$rc; $out"
check "$(printf '\n' | "$INSTALLER" --uninstall --pick "$PB" 2>&1 | grep -q '\[-\].*not installed here' && echo 1 || echo 0)" \
	"a game without GigaHack cannot be ticked for removal"

# Where the games are: asked first when no folder is named, so the installer
# can be started anywhere and pointed at the game. Run from a folder with no
# game near it, so "next to the installer" finds nothing.
echo "-- asking where the games are"
FB="$BED/fold"
rm -rf "$FB"; mkdir -p "$FB/nowhere/here" "$FB/lib/[RJ9] Deep Game/Deep Game v1.2" "$FB/emptydir"
mkgame "$FB/lib/[RJ9] Deep Game/Deep Game v1.2" MZ 'var $plugins = [];
'
mkgame "$FB/lib/Flat Game" MV 'var $plugins = [];
'
out=$(cd "$FB/nowhere/here" && printf '%s\n%s\n%s\n-1\n\n' "/no/such/folder" "$FB/emptydir" "$FB/lib" | "$INSTALLER" --pick 2>&1); rc=$?
check "$(echo "$out" | grep -q 'There is no folder at: /no/such/folder' && echo "$out" | grep -q 'No RPG Maker MV/MZ game in' && echo 1 || echo 0)" \
	"a missing folder and a folder with no game are both said, and the question comes back" "$out"
check "$(echo "$out" | grep -q 'Found 2 RPG Maker game' && echo 1 || echo 0)" \
	"a folder of games is searched two levels down (Title/Title v1.2/)" "$out"
check "$([ $rc -eq 0 ] && [ "$(has_gh "$FB/lib/Flat Game")$(has_gh "$FB/lib/[RJ9] Deep Game/Deep Game v1.2")" = 01 ] && echo 1 || echo 0)" \
	"...then the same list, sorted by path: untick game 1, Enter, and only game 2 gets it" "rc=$rc; $out"

# A folder dragged into Terminal arrives backslash-escaped with a trailing
# space; other tools quote it. Both must land on the same folder.
DRAG="$(printf '%s' "$FB/lib/[RJ9] Deep Game" | sed 's/[][ ]/\\&/g') "
out=$(cd "$FB/nowhere/here" && printf '%s\n\n' "$DRAG" | "$INSTALLER" --pick 2>&1); rc=$?
check "$([ $rc -eq 0 ] && [ "$(has_gh "$FB/lib/[RJ9] Deep Game/Deep Game v1.2")" = 1 ] && echo 1 || echo 0)" \
	"a folder dragged into Terminal (escaped, trailing space) is understood" "$DRAG | $out"
out=$(cd "$FB/nowhere/here" && printf '"%s"\nq\n' "$FB/lib/Flat Game" | "$INSTALLER" --pick 2>&1)
check "$(echo "$out" | grep -q 'Flat Game' && echo "$out" | grep -q 'Found 1 RPG Maker game' && echo 1 || echo 0)" \
	"a quoted path is understood too" "$out"
out=$(cd "$FB/nowhere/here" && printf '\nq\n' | "$INSTALLER" --pick 2>&1); rc=$?
check "$([ $rc -eq 0 ] && echo "$out" | grep -q 'No game was found next to this installer, so a folder is needed' && echo 1 || echo 0)" \
	"Enter with no game next to the installer asks again instead of guessing" "$out"
out=$(cd "$PB" && printf '\n\n' | "$INSTALLER" --dry-run --pick 2>&1)
check "$(echo "$out" | grep -q 'Enter on its own: use the' && echo "$out" | grep -q 'dryrun: ' && echo 1 || echo 0)" \
	"Enter on its own uses the games found next to the installer" "$out"

out=$(cd "$PB" && "$INSTALLER" --dry-run 2>&1)
check "$(echo "$out" | grep -q 'No terminal to ask in' && echo 1 || echo 0)" \
	"with no terminal and no folder, every game found is used, and the output says so" "$out"
out=$("$INSTALLER" --help 2>&1)
check "$(echo "$out" | grep -q -- '--pick' && ! echo "$out" | grep -q '^set -eu' && echo 1 || echo 0)" \
	"--help documents the choice and stops at the end of the header" "$(echo "$out" | tail -3)"

echo
#-----------------------------------------------------------------------------
# Every check above passed on GNU awk and every one of them failed on macOS,
# because the installer passed a 28-line block through `awk -v` — which BSD
# awk, the awk macOS ships, rejects outright with "newline in string ... at
# source line 1". A suite that exercises one awk implementation is a suite that
# tests one machine.
#
# So: re-run a full install / verify / uninstall cycle under every awk this
# machine actually has. On a Mac that is BSD awk, which is the one that
# matters; on a Linux box it is usually gawk plus whatever else is installed.
# Nothing is skipped silently — each implementation found is named.
# The Windows installer shipped once without ever being executed, and the first
# person to run it hit two defects in one go. It is a separate implementation of
# the same contract, so it gets the same checks — wherever a PowerShell exists
# to run them. Where none does, the suite says so rather than passing silently
# over an untested file.
echo "-- the Windows installer (PowerShell)"
PS_INSTALLER="$HERE/install/gigahack-install.ps1"
PS=""
for cand in pwsh powershell pwsh-preview; do
	command -v "$cand" >/dev/null 2>&1 && { PS="$cand"; break; }
done

# Windows PowerShell 5.1 — what the .bat launches — reads a script with no BOM
# as the ANSI code page, where the bytes of an em dash include 0x94, a double
# quote to its parser. Inside a double-quoted string that ends the string. ASCII
# only, checked here because it needs no PowerShell to check.
check "$(perl -ne 'exit 1 if /[^\x00-\x7F]/' "$PS_INSTALLER" && echo 1 || echo 0)" \
	"ps: the script is pure ASCII, so Windows PowerShell 5.1 reads it as written"

if [ -z "$PS" ]; then
	printf '  SKIP  no PowerShell on this machine, so gigahack-install.ps1 was not run.\n'
	printf '        It is a separate implementation of the same contract and it HAS\n'
	printf '        shipped broken before. Install one to cover it:\n'
	printf '            https://github.com/PowerShell/PowerShell/releases\n'
else
	printf '  using %s\n' "$($PS --version 2>&1 | head -1)"
	build_bed
	PSBED="$BED/psrelease"
	mkdir -p "$PSBED/js"
	cp -R "$HERE/gigahack/js/plugins" "$PSBED/js/plugins"
	cp "$HERE/gigahack/manifest.json" "$PSBED/"
	cp -R "$HERE/gigahack/profiles" "$PSBED/profiles"
	cp "$PS_INSTALLER" "$PSBED/"

	out="$("$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Path "$BED/pretty-mz" 2>&1)"; rc=$?
	check "$([ $rc -eq 0 ] && echo 1 || echo 0)" "ps: the installer completes" "$out"
	if parse "$BED/pretty-mz/js/plugins.js" >/dev/null 2>&1; then
		pass "ps: the rewritten plugins.js still parses as JavaScript"
	else
		fail "ps: the rewritten plugins.js does NOT parse" "$(head -c 200 "$BED/pretty-mz/js/plugins.js")"
	fi
	check "$([ "$(count_gh "$BED/pretty-mz/js/plugins.js")" = "$N_MODULES" ] && echo 1 || echo 0)" "ps: all $N_MODULES modules are listed"
	check "$(last_is_gh "$BED/pretty-mz/js/plugins.js")" "ps: GigaHack is last"
	check "$(order_ok "$BED/pretty-mz/js/plugins.js")" "ps: Core is first and Boot is last within the block"
	holes=$(parse "$BED/pretty-mz/js/plugins.js" | node -e '
		var d=""; process.stdin.on("data",function(c){d+=c}).on("end",function(){
			console.log(JSON.parse(d).filter(function(p){ return !p || !p.name }).length); });')
	check "$([ "$holes" = 0 ] && echo 1 || echo 0)" "ps: no holes in the array"

	"$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Path "$BED/pretty-mz" >/dev/null 2>&1
	check "$([ "$(count_gh "$BED/pretty-mz/js/plugins.js")" = "$N_MODULES" ] && echo 1 || echo 0)" "ps: installing twice does not duplicate"

	out="$("$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Path "$BED/pretty-mz" -Verify 2>&1)"; rc=$?
	check "$([ $rc -eq 0 ] && echo 1 || echo 0)" "ps: a good install verifies clean" "$out"

	"$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Path "$BED/pretty-mz" -Uninstall >/dev/null 2>&1
	check "$([ "$(count_gh "$BED/pretty-mz/js/plugins.js")" = 0 ] && echo 1 || echo 0)" "ps: uninstall removes every entry"
	n=$(ls "$BED/pretty-mz/js/plugins"/GigaHack_*.js 2>/dev/null | wc -l | tr -d ' ')
	check "$([ "$n" = 0 ] && echo 1 || echo 0)" "ps: uninstall removes every module file"

	# -Path treats [ ] as a wildcard; a DLsite-style name must still be found.
	PSBR="$BED/[RJ01234567] Some Game"
	mkgame "$PSBR" MZ 'var $plugins = [
{"name":"AlphaPlugin","status":true,"description":"","parameters":{}}
];
'
	out="$("$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Path "$PSBR" 2>&1)"; rc=$?
	check "$([ $rc -eq 0 ] && [ "$(count_gh "$PSBR/js/plugins.js")" = "$N_MODULES" ] && echo 1 || echo 0)" \
	      "ps: a path with brackets installs" "$out"
	"$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Path "$PSBR" -Uninstall >/dev/null 2>&1
	check "$([ "$(count_gh "$PSBR/js/plugins.js")" = 0 ] && echo 1 || echo 0)" "ps: ...and uninstalls"

	# Choosing the games, the same answers as the shell installer's picker.
	# Input is piped, so the script reads it through [Console]::In.
	PPB="$BED/pspick"
	rm -rf "$PPB"; mkdir -p "$PPB"
	mkgame "$PPB/a-one" MV 'var $plugins = [];
'
	mkgame "$PPB/b-two" MZ 'var $plugins = [];
'
	mkgame "$PPB/c-three" MZ 'var $plugins = [];
'
	printf '{"gameTitle":"%s"}' 'ルナと色欲の孤島' > "$PPB/b-two/data/System.json"
	ps_has() { grep -q '// >>> GigaHack' "$1/js/plugins.js" 2>/dev/null && echo 1 || echo 0; }
	out="$(printf '2\n\n' | "$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Pick -Path "$PPB" 2>&1)"; rc=$?
	check "$([ $rc -eq 0 ] && [ "$(ps_has "$PPB/a-one")$(ps_has "$PPB/b-two")$(ps_has "$PPB/c-three")" = 101 ] && echo 1 || echo 0)" \
	      "ps: untick game 2, Enter: games 1 and 3 get it and game 2 does not" "rc=$rc; $out"
	check "$(echo "$out" | grep -q 'ルナと色欲の孤島' && echo 1 || echo 0)" "ps: the list names a game by its gameTitle" "$out"
	out="$(printf 'x 9\nq\n' | "$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Pick -Path "$PPB" 2>&1)"; rc=$?
	check "$([ $rc -eq 0 ] && echo "$out" | grep -q 'not understood: x 9' && echo "$out" | grep -q 'Nothing was changed' && echo 1 || echo 0)" \
	      "ps: an answer it cannot use is named, and q changes nothing" "$out"
	out="$(printf -- '-\n+2-3\n\n' | "$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Uninstall -Pick -Path "$PPB" 2>&1)"; rc=$?
	check "$([ $rc -eq 0 ] && [ "$(ps_has "$PPB/a-one")$(ps_has "$PPB/c-three")" = 10 ] && echo 1 || echo 0)" \
	      "ps: uninstall asks too, and removes it only where ticked" "rc=$rc; $out"
	out="$("$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Pick -Path "$PPB" </dev/null 2>&1)"; rc=$?
	check "$([ $rc -eq 0 ] && echo "$out" | grep -q 'No answer' && echo 1 || echo 0)" "ps: closed input is a cancel, not a yes" "$out"

	# Where the games are, asked first when -Path is not given.
	PFB="$BED/psfold"
	rm -rf "$PFB"; mkdir -p "$PFB/nowhere" "$PFB/lib/[RJ9] Deep Game/Deep Game v1.2"
	mkgame "$PFB/lib/[RJ9] Deep Game/Deep Game v1.2" MZ 'var $plugins = [];
'
	mkgame "$PFB/lib/Flat Game" MV 'var $plugins = [];
'
	out="$(cd "$PFB/nowhere" && printf '%s\n"%s"\n-1\n\n' "/no/such/folder" "$PFB/lib" | "$PS" -NoProfile -File "$PSBED/gigahack-install.ps1" -Pick 2>&1)"; rc=$?
	check "$(echo "$out" | grep -q 'There is no folder at' && echo "$out" | grep -q 'Found 2 RPG Maker game' && echo 1 || echo 0)" \
	      "ps: asks where the games are, says what is wrong, and searches two levels down" "$out"
	check "$([ $rc -eq 0 ] && [ "$(ps_has "$PFB/lib/Flat Game")$(ps_has "$PFB/lib/[RJ9] Deep Game/Deep Game v1.2")" = 01 ] && echo 1 || echo 0)" \
	      "ps: ...then the same sorted list as the shell installer: untick 1, only game 2 gets it" "rc=$rc; $out"

	# The defect that reached a user: an installer copied INTO a game folder
	# adopted the GAME's own js/plugins as its payload and began backing up
	# plugins.js before finding out it had nothing to install.
	build_bed
	cp "$PS_INSTALLER" "$BED/pretty-mz/"
	before=$(cksum < "$BED/pretty-mz/js/plugins.js")
	# Run it FROM the game folder. Double-clicking sets the working directory to
	# the script's own folder, and the installer discovers games relative to the
	# working directory — so testing from anywhere else makes the check vacuous:
	# discovery looks somewhere harmless and the game is never touched for a
	# reason that has nothing to do with the fix.
	out=$(cd "$BED/pretty-mz" && "$PS" -NoProfile -File ./gigahack-install.ps1 2>&1); rc=$?
	after=$(cksum < "$BED/pretty-mz/js/plugins.js")
	check "$([ $rc -ne 0 ] && echo 1 || echo 0)" "ps: refuses when copied into a game folder"
	check "$([ "$before" = "$after" ] && echo 1 || echo 0)" "ps: ...without touching plugins.js first"
	check "$([ ! -f "$BED/pretty-mz/js/plugins.js.gigahack-backup" ] && echo 1 || echo 0)" "ps: ...and leaves no stray backup"
	check "$(echo "$out" | grep -qi 'looks like the GAME' && echo 1 || echo 0)" "ps: ...and names the mistake"
fi

# The shell installer had the identical flaw, so it gets the identical check.
build_bed
cp "$INSTALLER" "$BED/empty-mv/"
before=$(cksum < "$BED/empty-mv/js/plugins.js")
out=$(cd "$BED/empty-mv" && ./gigahack-install.sh 2>&1); rc=$?
after=$(cksum < "$BED/empty-mv/js/plugins.js")
check "$([ ! -f "$BED/empty-mv/js/plugins.js.gigahack-backup" ] && echo 1 || echo 0)" "sh: ...and leaves no stray backup"
check "$([ $rc -ne 0 ] && echo 1 || echo 0)" "sh: refuses when copied into a game folder"
check "$([ "$before" = "$after" ] && echo 1 || echo 0)" "sh: ...without touching plugins.js first"
check "$(echo "$out" | grep -qi 'looks like the GAME' && echo 1 || echo 0)" "sh: ...and names the mistake"

# A UNC working directory is what a Parallels or VMware share of a host drive
# looks like from Windows, and cmd.exe cannot cd into one.
check "$(grep -q 'pushd' "$HERE/install/gigahack-install.bat" && echo 1 || echo 0)" "bat: pushd, so a UNC share does not drop cmd into C:\\Windows"
check "$(file "$HERE/install/gigahack-install.bat" | grep -q CRLF && echo 1 || echo 0)" "bat: CRLF line endings, as Windows requires"

echo
#-----------------------------------------------------------------------------
echo "-- portability across awk implementations"

# Static first, because it holds even where only one awk exists: multi-line
# data must never reach `awk -v`.
if grep -nE "awk +-v +[A-Za-z_]+=\"\\\$" "$INSTALLER" >/dev/null 2>&1; then
	OFFENDERS="$(grep -nE 'awk +-v +[A-Za-z_]+=' "$INSTALLER" | head -5)"
	fail "the installer passes a shell variable through awk -v" "$OFFENDERS
        BSD awk rejects a literal newline in a -v assignment. Read the data as a
        file with NR == FNR instead."
else
	pass "the installer never passes a shell variable through awk -v"
fi

SHIM="$BED/awkshim"
AWKS=""
for cand in awk gawk mawk original-awk busybox; do
	command -v "$cand" >/dev/null 2>&1 || continue
	# busybox is only interesting if it actually provides awk.
	if [ "$cand" = busybox ]; then
		busybox awk 'BEGIN{exit 0}' >/dev/null 2>&1 || continue
	fi
	AWKS="$AWKS $cand"
done

for a in $AWKS; do
	[ "$a" = awk ] && continue            # already covered by everything above
	mkdir -p "$SHIM"
	if [ "$a" = busybox ]; then
		printf '#!/bin/sh\nexec busybox awk "$@"\n' > "$SHIM/awk"
	else
		printf '#!/bin/sh\nexec %s "$@"\n' "$(command -v "$a")" > "$SHIM/awk"
	fi
	chmod +x "$SHIM/awk"

	build_bed
	if PATH="$SHIM:$PATH" "$INSTALLER" "$BED/pretty-mz" >/dev/null 2>&1; then
		ok=1
	else
		ok=0
	fi
	check "$ok" "$a: the installer completes"
	if [ "$ok" = 1 ]; then
		check "$([ "$(count_gh "$BED/pretty-mz/js/plugins.js")" = "$N_MODULES" ] && echo 1 || echo 0)" "$a: all $N_MODULES modules are listed"
		check "$(last_is_gh "$BED/pretty-mz/js/plugins.js")" "$a: GigaHack is last"
		holes=$(parse "$BED/pretty-mz/js/plugins.js" | node -e '
			var d=""; process.stdin.on("data",function(c){d+=c}).on("end",function(){
				console.log(JSON.parse(d).filter(function(p){ return !p || !p.name }).length);
			});')
		check "$([ "$holes" = 0 ] && echo 1 || echo 0)" "$a: no holes in the array"
		PATH="$SHIM:$PATH" "$INSTALLER" --uninstall "$BED/pretty-mz" >/dev/null 2>&1
		check "$([ "$(count_gh "$BED/pretty-mz/js/plugins.js")" = 0 ] && echo 1 || echo 0)" "$a: uninstall is clean"
	fi
	rm -rf "$SHIM"
done

if [ -z "$(echo $AWKS | sed 's/awk//g' | tr -d ' ')" ]; then
	printf '  NOTE  only one awk on this machine (%s) — the cross-implementation\n' "$(awk --version 2>&1 | head -1 | cut -c1-40)"
	printf '        checks could not run. Install original-awk (the BSD awk macOS\n'
	printf '        ships) to cover the case that broke every macOS install.\n'
fi

echo
#-----------------------------------------------------------------------------
echo "-- discovery finds games without being told where they are"
build_bed
out=$(cd "$BED" && "$INSTALLER" --dry-run 2>&1)
for want in pretty-mz empty-mv Bundle.app; do
	check "$(echo "$out" | grep -q "$want" && echo 1 || echo 0)" "discovery found $want"
done

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
