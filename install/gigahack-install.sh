#!/usr/bin/env sh
#=============================================================================
# GigaHack MV/MZ — installer (macOS, Linux)
#-----------------------------------------------------------------------------
# Usage:
#   ./gigahack-install.sh [game-folder ...]     install or update
#   ./gigahack-install.sh --uninstall [folder]  remove cleanly
#   ./gigahack-install.sh --verify [folder]     check without changing anything
#   ./gigahack-install.sh --dry-run [folder]    show what would change
#   ./gigahack-install.sh --all                 every game found, without asking
#   ./gigahack-install.sh --pick [folder]       ask which games, even with a folder
#
# With no folder it asks where the games are — type a path, or drag the folder
# into the terminal window; Enter on its own uses the games found next to the
# installer. It then lists each game with what is installed in it, and asks
# which ones to install into:
#
#   2  1 3  2-4   switch those games on or off
#   +2  -2        turn game 2 on / off
#   +  -          turn every game on / off
#   Enter         go ahead with the ticked games      q   quit, change nothing
#
# Discovery, not a hardcoded list: a hardcoded list is wrong the moment a copy
# of the game exists that is not on it, and the failure has no symptom — the
# installer reports success for the folders it knows about while the copy
# actually being played keeps whatever it had. With no terminal to ask in
# (a pipe, a script) every game found is used, as --all does.
#
# WHAT THIS TOUCHES
#   <root>/js/plugins/GigaHack_*.js   copied in (new files, ours)
#   <root>/js/plugins.js              one entry per module, appended between markers
#   <root>/js/plugins.js.gigahack-backup   the original, kept forever
#
# Nothing else is written, ever. --uninstall restores the file byte for byte.
#
# WHY IT APPENDS RATHER THAN PREPENDS
#   Every GigaHack alias must be outermost, or a plugin loading later wraps
#   ours and can intercept or undo what we do. Being last in plugins.js is
#   what guarantees that. The mod re-checks at runtime and says so when a
#   game update has changed it.
#=============================================================================
set -eu

VERSION="2.3.1"
BEGIN_MARK="// >>> GigaHack ${VERSION} BEGIN — installed automatically; edit at your own risk"
END_MARK="// <<< GigaHack END"
ANY_BEGIN="// >>> GigaHack"
BACKUP_SUFFIX=".gigahack-backup"

SRC="$(cd "$(dirname "$0")" && pwd)"

# Temp files this run is holding, so an interrupt does not leave them behind.
#
# It already has. A game folder on this machine still carries a 137KB
# plugins.js.gigahack-tmp10 and three empty .err files from a run that was
# killed between writing them and cleaning up — the normal paths all remove
# them, and none of the normal paths ran. Nothing looked for them afterwards
# either, so they sat there for weeks: litter in somebody else's game folder,
# which is the one place this script has no business leaving anything.
#
# Newline-separated, never space-separated. A game folder path has spaces in
# it, and word-splitting on space is how "A New Dawn 5.3.2 mac" became three
# targets, each confidently reported as not a game folder.
GH_TMPS=""
tmp_track() { GH_TMPS="$GH_TMPS$1
"; }
cleanup_tmps() {
	[ -n "$GH_TMPS" ] || return 0
	printf '%s' "$GH_TMPS" | while IFS= read -r f; do
		[ -n "$f" ] && rm -f "$f"
	done
}
# INT and TERM must EXIT, not just clean up: a trap that returns hands control
# back to the next command, so Ctrl-C deleted the temp files and then carried on
# installing into every remaining game. exit runs the EXIT trap as well, and a
# second cleanup is harmless.
trap cleanup_tmps EXIT
trap 'cleanup_tmps; exit 130' INT
trap 'cleanup_tmps; exit 143' TERM

# Everything a killed run of this script could have left beside plugins.js.
# One list, because verify reports them and uninstall removes them and two
# copies of a glob would drift.
strays_beside() {
	for f in "$1".gigahack-tmp* "$1".gigahack-ent* "$1".gigahack-strip*; do
		[ -e "$f" ] || continue
		printf '%s\n' "$f"
	done
}

# Find the payload by MANIFEST, never by the presence of js/plugins.
#
# Every RPG Maker game has a js/plugins folder, so testing for one cannot tell
# "the GigaHack release folder" from "the game somebody copied this script
# into". It used to, and the consequence was worse than a wrong guess: on a
# flat-layout game the installer adopted the GAME's own plugins folder as its
# payload and began backing up plugins.js before discovering it had nothing to
# install. manifest.json beside js/plugins/GigaHack_Core.js is unambiguous, and
# requiring both catches a half-extracted archive here instead of halfway
# through an install.
payload_at() {
	[ -f "$1/manifest.json" ] && [ -f "$1/js/plugins/GigaHack_Core.js" ]
}

PAYLOAD=""; MANIFEST=""
for cand in "$SRC" "$SRC/.." "$SRC/gigahack" "$SRC/../gigahack"; do
	if payload_at "$cand"; then
		root="$(cd "$cand" && pwd)"
		PAYLOAD="$root/js/plugins"
		MANIFEST="$root/manifest.json"
		break
	fi
done

if [ -z "$PAYLOAD" ]; then
	echo "" >&2
	echo "The GigaHack files are not next to this installer." >&2
	echo "" >&2
	echo "  This script is in:  $SRC" >&2
	echo "  It needs manifest.json and js/plugins/GigaHack_Core.js beside it." >&2
	echo "" >&2
	# Name the specific mistake. Anyone reaching this has almost certainly
	# copied the installer INTO their game, which is the one place it cannot
	# be — it has to keep its own files to copy FROM.
	if [ -f "$SRC/index.html" ] || [ -f "$SRC/js/plugins.js" ] || [ -f "$SRC/www/index.html" ]; then
		echo "  This folder looks like the GAME, not the GigaHack folder." >&2
		echo "  The installer does not go inside the game. Leave it where you unpacked" >&2
		echo "  it and run it from there — it will find this game on its own, or you" >&2
		echo "  can point it straight at one:" >&2
		echo "" >&2
		echo "      ./gigahack-install.sh \"$SRC\"" >&2
		echo "" >&2
	fi
	echo "  The unpacked folder should contain:" >&2
	echo "" >&2
	echo "      GigaHack-${VERSION}/" >&2
	echo "        manifest.json" >&2
	echo "        js/plugins/GigaHack_Core.js   (and the rest)" >&2
	echo "        profiles/" >&2
	echo "        gigahack-install.sh" >&2
	echo "" >&2
	exit 1
fi

MODE=install
TARGETS=""
PICK=auto       # auto: ask when the games were discovered and a terminal is attached

for arg in "$@"; do
	case "$arg" in
		--uninstall) MODE=uninstall ;;
		--verify)    MODE=verify ;;
		--dry-run)   MODE=dryrun ;;
		--all|--yes|-y) PICK=no ;;
		--pick)      PICK=yes ;;
		--help|-h)
			# The header comment, up to the banner that closes it — not a line
			# count, which printed the first line of code after it.
			awk 'NR >= 3 { if (/^#====/) exit; sub(/^# ?/, ""); print }' "$0"
			exit 0 ;;
		-*)
			echo "error: unknown option $arg" >&2; exit 1 ;;
		*)  TARGETS="$TARGETS
$arg" ;;
	esac
done

#-----------------------------------------------------------------------------
# Module list — read from the manifest so the installer and the mod can never
# disagree about what a complete install is.
#-----------------------------------------------------------------------------
modules() {
	if [ -f "$MANIFEST" ]; then
		sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\(GigaHack_[A-Za-z]*\)".*/\1/p' "$MANIFEST"
	else
		# Fall back to the files on disk in the order the manifest would give.
		# Alphabetical order is WRONG here — load order is significant — so if
		# the manifest is missing we refuse rather than guess.
		echo "error: $MANIFEST is missing and load order cannot be guessed." >&2
		echo "       Alphabetical order would load Boot before Core and nothing would work." >&2
		exit 1
	fi
}

#-----------------------------------------------------------------------------
# Discovery
#
# A folder is a game root when it holds index.html and js/plugins.js. Both are
# required: js/ alone matches a source checkout, and index.html alone matches
# a web page. The engine is read from which core file is present.
#-----------------------------------------------------------------------------
engine_of() {
	if [ -f "$1/js/rmmz_core.js" ]; then echo MZ
	elif [ -f "$1/js/rpg_core.js" ]; then echo MV
	else echo unknown
	fi
}

game_root_p() {
	[ -f "$1/index.html" ] && [ -f "$1/js/plugins.js" ] && [ -d "$1/js/plugins" ]
}

discover() {
	base="$1"
	# Plain layout, www/ deploy, and macOS .app bundles, to a sane depth. Two
	# levels down as well, because "Games/Title/Title v1.2/" is how a game
	# unpacked into a folder of its own usually looks.
	for cand in \
		"$base" \
		"$base"/* \
		"$base"/*/* \
		"$base"/*/www \
		"$base"/*/*/www \
		"$base"/www \
		"$base"/*.app/Contents/Resources/app.nw \
		"$base"/*/*.app/Contents/Resources/app.nw \
		"$base"/*.app/Contents/Resources/app.nw/www \
		"$base"/*/*.app/Contents/Resources/app.nw/www
	do
		[ -d "$cand" ] || continue
		if game_root_p "$cand"; then
			( cd "$cand" && pwd )
		fi
	done | LC_ALL=C sort -u
	# Sorted by path, byte order: the same folders get the same numbers in the
	# list on every machine, and in the Windows installer, which sorts the same.
}

#-----------------------------------------------------------------------------
# Choosing the games
#
# Discovery finds every game under two folders, and that is rarely the same
# thing as every game somebody wants a mod menu in. So the list is shown with
# what each one is and what is in it, and the player ticks the ones they mean.
#
# POSIX sh has no arrays, so each game's fields live in numbered variables
# (root_1, sel_1, ...) set through eval. Every eval assigns the VALUE of an
# ordinary variable — `eval "root_$n=\$r"` — so a path with spaces, quotes or
# brackets is never re-parsed as shell.
#-----------------------------------------------------------------------------

# The name a player knows the game by: gameTitle from data/System.json, else
# the folder — and for a www/ deploy or a macOS bundle, the folder that names
# it rather than "www" or "app.nw". C locale so a title in any script passes
# through byte for byte instead of stopping sed at the first multibyte char.
title_of() {
	gt=""
	if [ -f "$1/data/System.json" ]; then
		gt="$(LC_ALL=C sed -n 's/.*"gameTitle"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$1/data/System.json" 2>/dev/null | head -n 1)" || gt=""
	fi
	if [ -z "$gt" ]; then
		gd="$1"
		case "$gd" in */www) gd="${gd%/www}" ;; esac
		case "$gd" in */Contents/Resources/app.nw) gd="${gd%/Contents/Resources/app.nw}" ;; esac
		gt="$(basename "$gd")"; gt="${gt%.app}"
	fi
	printf '%s' "$gt"
}

# The GigaHack version installed in a game, read off its marker; empty when
# there is none, "?" for a block whose marker carries no version.
installed_of() {
	grep -q "$ANY_BEGIN" "$1/js/plugins.js" 2>/dev/null || return 0
	gv="$(LC_ALL=C sed -n 's|.*// >>> GigaHack \([0-9][0-9A-Za-z.-]*\) BEGIN.*|\1|p' "$1/js/plugins.js" 2>/dev/null | head -n 1)" || gv=""
	printf '%s' "${gv:-?}"
}

pick_init() {
	PICK_N=0
	pk_ifs="$IFS"; IFS='
'
	set -f
	for r in $roots; do
		set +f
		[ -n "$r" ] || continue
		PICK_N=$((PICK_N + 1))
		e="$(engine_of "$r")"; v="$(installed_of "$r")"; tt="$(title_of "$r")"
		can=1; on=1
		if [ "$e" = unknown ]; then
			can=0; nt="not an MV or MZ game (no rpg_core.js or rmmz_core.js)"
		elif [ "$MODE" = uninstall ]; then
			if [ -z "$v" ]; then can=0; nt="GigaHack is not installed here"
			else nt="GigaHack $v installed"; fi
		elif [ ! -w "$r/js/plugins.js" ] || [ ! -w "$r/js/plugins" ]; then
			can=0; nt="js/ is not writable — run with the rights that installed the game"
		elif [ -z "$v" ]; then
			nt="not installed"
		elif [ "$v" = "$VERSION" ]; then
			on=0; nt="GigaHack $v installed, up to date"
		else
			nt="GigaHack $v installed — updates to $VERSION"
		fi
		[ "$can" = 1 ] || on=0
		eval "root_$PICK_N=\$r; eng_$PICK_N=\$e; title_$PICK_N=\$tt; note_$PICK_N=\$nt; can_$PICK_N=\$can; sel_$PICK_N=\$on"
	done
	set +f
	IFS="$pk_ifs"
}

pick_show() {
	say ""
	i=1
	while [ "$i" -le "$PICK_N" ]; do
		eval "c=\$can_$i; s=\$sel_$i; e=\$eng_$i; tt=\$title_$i; nt=\$note_$i; r=\$root_$i"
		if [ "$c" != 1 ]; then box="[-]"; elif [ "$s" = 1 ]; then box="[x]"; else box="[ ]"; fi
		printf '  %s %2d  %s  [%s]  %s\n' "$box" "$i" "$tt" "$e" "$nt"
		printf '            %s\n' "$r"
		i=$((i + 1))
	done
	say ""
}

pick_all() {
	i=1
	while [ "$i" -le "$PICK_N" ]; do
		eval "c=\$can_$i"
		[ "$c" = 1 ] && eval "sel_$i=\$1"
		i=$((i + 1))
	done
	return 0
}

# One token of an answer. Returns 1 when it is not understood.
pick_apply() {
	tok="$1"; op=t
	case "$tok" in
		+|a|A|all|'*') pick_all 1; return 0 ;;
		-|n|N|none)    pick_all 0; return 0 ;;
		+*) op=1; tok="${tok#+}" ;;
		-*) op=0; tok="${tok#-}" ;;
	esac
	case "$tok" in
		*-*) lo="${tok%%-*}"; hi="${tok#*-}" ;;
		*)   lo="$tok"; hi="$tok" ;;
	esac
	case "$lo" in ''|*[!0-9]*) return 1 ;; esac
	case "$hi" in ''|*[!0-9]*) return 1 ;; esac
	if [ "$lo" -gt "$hi" ]; then x="$lo"; lo="$hi"; hi="$x"; fi
	if [ "$lo" -lt 1 ] || [ "$hi" -gt "$PICK_N" ]; then return 1; fi
	j="$lo"
	while [ "$j" -le "$hi" ]; do
		eval "c=\$can_$j; s=\$sel_$j"
		if [ "$c" = 1 ]; then
			case "$op" in
				t) if [ "$s" = 1 ]; then s=0; else s=1; fi ;;
				*) s="$op" ;;
			esac
			eval "sel_$j=\$s"
		else
			PICK_LOCKED="$PICK_LOCKED $j"
		fi
		j=$((j + 1))
	done
	return 0
}

pick_roots() {
	pick_init
	case "$MODE" in
		uninstall) verb="remove GigaHack from" ;;
		dryrun)    verb="show what would change in" ;;
		*)         verb="install into" ;;
	esac
	say "Found $PICK_N RPG Maker game(s):"
	while :; do
		pick_show
		say "Type numbers to tick or untick games (2, 1 3, 2-4), +2 / -2 to turn one"
		say "on / off, + / - for all of them."
		say "Enter: $verb the ticked games.   q: quit without changing anything."
		printf '> '
		if ! IFS= read -r ans; then
			say ""; say "No answer — nothing was changed."
			exit 0
		fi
		ans="$(printf '%s' "$ans" | tr ',\t' '  ')"
		trimmed="$(printf '%s' "$ans" | tr -d ' ')"
		[ -n "$trimmed" ] || break
		case "$trimmed" in q|Q|quit|exit) say "Nothing was changed."; exit 0 ;; esac
		PICK_LOCKED=""; unknown=""
		set -f
		for tok in $ans; do
			pick_apply "$tok" || unknown="$unknown $tok"
		done
		set +f
		[ -z "$unknown" ] || say "  not understood:$unknown"
		[ -z "$PICK_LOCKED" ] || say "  cannot be ticked:$PICK_LOCKED — the reason is beside it"
	done

	roots=""
	i=1
	while [ "$i" -le "$PICK_N" ]; do
		eval "s=\$sel_$i; r=\$root_$i"
		if [ "$s" = 1 ]; then roots="$roots
$r"; fi
		i=$((i + 1))
	done
	roots="$(printf '%s\n' "$roots" | awk 'NF')"
	if [ -z "$roots" ]; then
		say "No game ticked — nothing was changed."
		exit 0
	fi
	say ""
}

# A path as typed — or as a terminal pastes a folder dragged into it: Terminal
# and iTerm backslash-escape every space and bracket and add a trailing space;
# other tools wrap the whole path in quotes instead. Both are undone, and a
# leading ~ is the home folder.
clean_path() {
	cp_p="$(printf '%s' "$1" | LC_ALL=C sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
	case "$cp_p" in
		\'*\') cp_p="${cp_p#\'}"; cp_p="${cp_p%\'}" ;;
		\"*\") cp_p="${cp_p#\"}"; cp_p="${cp_p%\"}" ;;
		*)     cp_p="$(printf '%s' "$cp_p" | LC_ALL=C sed 's/\\\(.\)/\1/g')" ;;
	esac
	case "$cp_p" in
		"~")   cp_p="$HOME" ;;
		"~/"*) cp_p="$HOME/${cp_p#\~/}" ;;
	esac
	printf '%s' "$cp_p"
}

# Where the games are. Asked before which of them, so the installer can be
# started from anywhere — a double-click in Downloads — and pointed at the game
# instead of having to be unpacked next to it.
ask_folder() {
	near="$(discover ".")
$(discover "..")"
	near="$(printf '%s\n' "$near" | awk 'NF && !seen[$0]++')"
	n_near=0
	if [ -n "$near" ]; then n_near="$(printf '%s\n' "$near" | grep -c .)"; fi
	while :; do
		say "Where is the game? Type the path of its folder — or of a folder holding"
		say "several games — or drag the folder into this window, then press Enter."
		if [ "$n_near" -gt 0 ]; then
			say "Enter on its own: use the $n_near game(s) found next to this installer."
		fi
		say "q: quit without changing anything."
		printf '> '
		if ! IFS= read -r raw; then
			say ""; say "No answer — nothing was changed."
			exit 0
		fi
		p="$(clean_path "$raw")"
		case "$p" in q|Q|quit|exit) say "Nothing was changed."; exit 0 ;; esac
		if [ -z "$p" ]; then
			if [ "$n_near" -gt 0 ]; then roots="$near"; return 0; fi
			say "  No game was found next to this installer, so a folder is needed."
			say ""
			continue
		fi
		if [ ! -d "$p" ]; then
			say "  There is no folder at: $p"
			say ""
			continue
		fi
		if game_root_p "$p"; then
			roots="$(cd "$p" && pwd)"
		else
			roots="$(discover "$p")"
		fi
		if [ -n "$roots" ]; then return 0; fi
		say "  No RPG Maker MV/MZ game in $p, or in the folders inside it."
		say "  A game folder holds index.html next to js/ (on macOS, inside"
		say "  YourGame.app/Contents/Resources/app.nw)."
		say ""
	done
}

#-----------------------------------------------------------------------------
# plugins.js surgery
#
# The file is `var $plugins = [ {...}, {...} ];`. We do not parse it as
# JavaScript — a game may have reformatted or minified it, and a parser that
# is wrong about one game is worse than no parser. Instead:
#
#   1. Strip any previous GigaHack block, between its markers.
#   2. Find the LAST ']' in the file. That closes the array on every real
#      plugins.js, whatever the formatting.
#   3. Look at the last non-space character before it to decide whether a
#      separating comma is needed.
#   4. Insert our entries there.
#
# Step 3 is the whole trick, and it has three cases: '}' (a plugin precedes
# us, add a comma), ',' (a trailing comma is already there, add none), and
# '[' (the array is empty, add none).
#-----------------------------------------------------------------------------
strip_block() {
	# $1 = file. Removes the GigaHack block AND the separating comma we put in
	# front of it.
	#
	# Dropping the comma is not tidiness. `[{"A"},,{"B"}]` is a legal array
	# literal with a HOLE in it: $plugins[1] is undefined, PluginManager reads
	# `plugin.name` off it and throws during boot — a red screen, from a file
	# that looks fine in a diff. It happens on every reinstall and every
	# uninstall, which is to say on the two paths a user is most likely to
	# take after something already went wrong.
	#
	# The comma may be on its own line (a formatted plugins.js) or at the end
	# of the preceding line (a minified one), so each line is held back until
	# the next is read and the comma is stripped from the held line.
	awk '
		{
			if ($0 ~ /^\/\/ >>> GigaHack/) {
				sub(/,[ \t\r]*$/, "", prev)
				if (prev ~ /^[ \t\r]*$/) havePrev = 0
				inblock = 1
				next
			}
			if (inblock) {
				if ($0 ~ /^\/\/ <<< GigaHack END/) inblock = 0
				next
			}
			if (havePrev) print prev
			prev = $0; havePrev = 1
		}
		END { if (havePrev) print prev }
	' "$1"
}

build_entries() {
	# Emits the block, without a leading comma; the caller adds one if needed.
	printf '%s\n' "$BEGIN_MARK"
	first=1
	modules | while IFS= read -r m; do
		[ -n "$m" ] || continue
		if [ "$first" -eq 1 ]; then first=0; else printf ',\n'; fi
		printf '{"name":"%s","status":true,"description":"GigaHack %s","parameters":{}}' "$m" "$VERSION"
	done
	printf '\n%s\n' "$END_MARK"
}

insert_block() {
	# $1 = a file holding the entries block
	# $2 = a file holding the stripped plugins.js
	# Writes the new file to stdout.
	#
	# The entries arrive as a FILE, not through `awk -v`. Passing them as a
	# variable works on GNU awk and fails on every other implementation:
	# BSD awk — which is what macOS ships as /usr/bin/awk — rejects a literal
	# newline inside a -v assignment outright, with
	#
	#     awk: newline in string // >>> GigaHack 2.0.... at source line 1
	#
	# and exits 2. The installer then refused to touch plugins.js, correctly,
	# and every macOS install failed. Reading two files with NR == FNR is
	# portable across gawk, BSD awk, mawk and busybox awk alike.
	#
	# awk is used at all — rather than sed or shell — because the whole file is
	# read into one string, so the last ']' is unambiguous even on a minified
	# single-line plugins.js.
	awk '
		NR == FNR { entries = entries $0 "\n"; next }
		{ buf = buf $0 "\n" }
		END {
			# Find the last "]" in the file.
			pos = 0
			for (i = length(buf); i > 0; i--) {
				if (substr(buf, i, 1) == "]") { pos = i; break }
			}
			if (pos == 0) {
				print "GIGAHACK_NO_ARRAY" > "/dev/stderr"
				exit 3
			}
			head = substr(buf, 1, pos - 1)
			tail = substr(buf, pos)

			# Last significant character before the "]".
			sep = ""
			for (i = length(head); i > 0; i--) {
				c = substr(head, i, 1)
				if (c == " " || c == "\t" || c == "\n" || c == "\r") continue
				if (c == "}") sep = ",\n"          # a plugin precedes us
				else if (c == ",") sep = "\n"      # trailing comma already there
				else if (c == "[") sep = "\n"      # empty array
				else {
					print "GIGAHACK_ODD_CHAR:" c > "/dev/stderr"
					exit 4
				}
				break
			}
			# `entries` already ends in a newline, having been read line by
			# line. That newline is load-bearing: the END marker is a line
			# comment, so without it the closing "];" lands on the commented
			# line and the whole array disappears while the file still looks
			# right in a diff.
			printf "%s%s%s%s", head, sep, entries, tail
		}
	' "$1" "$2"
}

#-----------------------------------------------------------------------------
# Per-root operations
#-----------------------------------------------------------------------------
ok=0; failed=0; skipped=0

say()  { printf '%s\n' "$*"; }
step() { printf '  %s\n' "$*"; }
bad()  { printf '  ! %s\n' "$*" >&2; }

do_verify() {
	root="$1"
	eng="$(engine_of "$root")"
	say "$root  [$eng]"

	missing=""; unreadable=""; n=0
	for m in $(modules); do
		n=$((n + 1))
		f="$root/js/plugins/$m.js"
		if [ ! -f "$f" ]; then
			missing="$missing $m"
		elif [ ! -r "$f" ]; then
			# A file the game cannot READ is invisible, not broken: existsSync
			# needs only directory permission, so presence, size and checksum
			# all report fine while every read fails and the module silently
			# does not exist.
			unreadable="$unreadable $m"
		fi
	done

	listed=0
	if grep -q "$ANY_BEGIN" "$root/js/plugins.js" 2>/dev/null; then listed=1; fi

	last=1
	if [ "$listed" -eq 1 ]; then
		# Is our block genuinely last? Anything after the END marker that
		# looks like a plugin entry means a game update appended to the file.
		if sed -n "/$(printf '%s' "$END_MARK" | sed 's/[][\.*^$/]/\\&/g')/,\$p" "$root/js/plugins.js" \
			| grep -q '"name"'; then last=0; fi
	fi

	# Anything a killed run left beside plugins.js. It does not stop the game
	# — PluginManager reads plugins.js and nothing else — so nothing would ever
	# have said so, which is exactly why it is said here.
	strays="$(strays_beside "$root/js/plugins.js")"
	nstray=0
	if [ -n "$strays" ]; then nstray="$(printf '%s\n' "$strays" | grep -c .)"; fi

	if [ -n "$missing" ]; then bad "missing:$missing"; fi
	if [ -n "$unreadable" ]; then
		bad "present but NOT READABLE by the game:$unreadable"
		bad "fix: chmod 644 $root/js/plugins/GigaHack_*.js"
	fi
	if [ "$listed" -eq 0 ]; then
		bad "js/plugins.js does not list GigaHack."
		bad "If the game was updated it may have replaced that file — re-run this installer."
	elif [ "$last" -eq 0 ]; then
		bad "GigaHack is listed but NOT LAST in js/plugins.js."
		bad "Plugins after it wrap our hooks and can undo what the menu does. Re-run this installer."
	fi

	if [ "$nstray" -gt 0 ]; then
		step "$nstray leftover file(s) from an interrupted run are sitting in js/ — harmless to the"
		step "game, and removed by:  $0 --uninstall \"$root\"   (or delete them by hand)"
		printf '%s\n' "$strays" | while IFS= read -r f; do [ -n "$f" ] && step "  $f"; done
	fi

	if [ -z "$missing" ] && [ -z "$unreadable" ] && [ "$listed" -eq 1 ] && [ "$last" -eq 1 ]; then
		step "ok — $n modules present and readable, listed last in js/plugins.js"
		return 0
	fi
	return 1
}

do_install() {
	root="$1"; dry="$2"
	eng="$(engine_of "$root")"
	say "$root  [$eng]"

	if [ "$eng" = unknown ]; then
		bad "no js/rpg_core.js or js/rmmz_core.js — this does not look like an MV or MZ game."
		skipped=$((skipped + 1)); return 1
	fi

	pj="$root/js/plugins.js"
	if [ ! -w "$pj" ] || [ ! -w "$root/js/plugins" ]; then
		bad "js/plugins.js or js/plugins/ is not writable."
		bad "A Steam install may need the game folder made writable first, or copy the game elsewhere."
		failed=$((failed + 1)); return 1
	fi

	# 1. Back up the original ONCE, and never overwrite that backup — the
	#    point of it is to hold the file as the game shipped it, and a second
	#    run would otherwise capture our own edit as the "original".
	#
	#    The exception is a plugins.js with no GigaHack block in it. That is
	#    the game's own file as it stands NOW — a game update replaced it — so
	#    it supersedes the old backup. Keeping the old one would make a later
	#    uninstall put back the plugin list from before the update.
	#
	#    Every cp here is checked: do_install runs under `|| true`, which turns
	#    set -e off for the whole function.
	if [ ! -f "$pj$BACKUP_SUFFIX" ]; then
		if [ "$dry" = 1 ]; then step "would back up js/plugins.js"
		elif cp "$pj" "$pj$BACKUP_SUFFIX"; then step "backed up js/plugins.js -> plugins.js$BACKUP_SUFFIX"
		else
			bad "could not back up js/plugins.js. Nothing was changed."
			failed=$((failed + 1)); return 1
		fi
	elif ! grep -q "$ANY_BEGIN" "$pj" 2>/dev/null; then
		if [ "$dry" = 1 ]; then step "would refresh the backup (js/plugins.js has no GigaHack entries, so it is the game's current file)"
		elif cp "$pj" "$pj$BACKUP_SUFFIX"; then step "backup refreshed — js/plugins.js had no GigaHack entries, so it is the game's current file"
		else
			bad "could not refresh plugins.js$BACKUP_SUFFIX from the game's current js/plugins.js. Nothing was changed."
			failed=$((failed + 1)); return 1
		fi
	else
		step "backup already exists (kept from the first install)"
	fi

	# 2. Copy the modules.
	n=0
	for m in $(modules); do
		src="$PAYLOAD/$m.js"
		if [ ! -f "$src" ]; then
			bad "payload is incomplete: $m.js is missing from $PAYLOAD"
			failed=$((failed + 1)); return 1
		fi
		if [ "$dry" != 1 ]; then
			if ! cp "$src" "$root/js/plugins/$m.js"; then
				bad "could not copy $m.js into js/plugins/ — js/plugins.js was left untouched."
				bad "If an earlier install ran with sudo, those files belong to root: re-run it the same way."
				failed=$((failed + 1)); return 1
			fi
			# 644 explicitly. Two modules once shipped mode 600 owned by root;
			# every check passed and every read failed.
			chmod 644 "$root/js/plugins/$m.js"
		fi
		n=$((n + 1))
	done
	step "$([ "$dry" = 1 ] && echo would copy || echo copied) $n modules into js/plugins/"

	# 3. Rewrite plugins.js.
	tmp="$pj.gigahack-tmp$$"
	ent="$pj.gigahack-ent$$"
	strip="$pj.gigahack-strip$$"
	tmp_track "$tmp"; tmp_track "$tmp.err"; tmp_track "$ent"; tmp_track "$strip"
	build_entries > "$ent"
	strip_block "$pj" > "$strip"
	if ! insert_block "$ent" "$strip" > "$tmp" 2>"$tmp.err"; then
		err="$(cat "$tmp.err" 2>/dev/null || true)"
		rm -f "$tmp" "$tmp.err" "$ent" "$strip"
		case "$err" in
			*GIGAHACK_NO_ARRAY*)
				bad "js/plugins.js has no ']' — it is not the array this expects. Left untouched." ;;
			*GIGAHACK_ODD_CHAR*)
				bad "js/plugins.js ends in a shape this installer does not recognise ($err). Left untouched." ;;
			*)  bad "could not rewrite js/plugins.js: $err" ;;
		esac
		bad "Add the GigaHack entries by hand — manifest.json lists them, in order — or restore plugins.js$BACKUP_SUFFIX and report this."
		failed=$((failed + 1)); return 1
	fi
	rm -f "$tmp.err" "$ent" "$strip"

	# 4. Sanity-check the result BEFORE replacing anything. A plugins.js that
	#    does not parse is a red screen on next launch.
	if ! grep -q '\$plugins' "$tmp"; then
		rm -f "$tmp"
		bad "the rewritten js/plugins.js lost its \$plugins declaration. Left untouched."
		failed=$((failed + 1)); return 1
	fi
	got="$(grep -c '"GigaHack_' "$tmp" || true)"
	want="$(modules | grep -c . )"
	if [ "$got" -ne "$want" ]; then
		rm -f "$tmp"
		bad "the rewritten js/plugins.js has $got GigaHack entries, expected $want. Left untouched."
		failed=$((failed + 1)); return 1
	fi

	if [ "$dry" = 1 ]; then
		step "would write js/plugins.js with $want entries appended at the end"
		rm -f "$tmp"
	else
		if ! mv "$tmp" "$pj"; then
			rm -f "$tmp"
			bad "could not replace js/plugins.js. Left untouched."
			failed=$((failed + 1)); return 1
		fi
		chmod 644 "$pj"
		step "js/plugins.js updated — $want entries, appended last"
	fi

	if [ "$dry" != 1 ]; then
		do_verify "$root" >/dev/null 2>&1 && step "verified" || { bad "verification failed after install — run --verify for detail"; failed=$((failed + 1)); return 1; }
	fi
	ok=$((ok + 1))
	return 0
}

do_uninstall() {
	root="$1"
	say "$root"
	pj="$root/js/plugins.js"

	# plugins.js FIRST, and the module files only once it no longer lists
	# them. The other order, with an unchecked cp, deleted the modules and
	# then the backup when the restore failed — a plugins.js listing files
	# that no longer exist is a red screen on launch, and the only copy of
	# the original was gone. do_uninstall runs under `|| true`, so set -e is
	# off here and every step is checked by hand.
	#
	# Through a temp file and mv, as install does: replacing the file needs
	# only the folder to be writable, so a plugins.js left owned by root by
	# a sudo install is still restored.
	tmp="$pj.gigahack-tmp$$"
	tmp_track "$tmp"
	if [ -f "$pj$BACKUP_SUFFIX" ]; then
		if cp "$pj$BACKUP_SUFFIX" "$tmp" && mv "$tmp" "$pj"; then
			rm -f "$pj$BACKUP_SUFFIX"
			step "js/plugins.js restored from the backup, byte for byte"
		else
			rm -f "$tmp"
			bad "could not restore js/plugins.js from plugins.js$BACKUP_SUFFIX — nothing was removed."
			bad "Check that you can read the backup and write to js/ (an install run with sudo needs sudo here too)."
			failed=$((failed + 1)); return 1
		fi
	elif grep -q "$ANY_BEGIN" "$pj" 2>/dev/null; then
		# strip_block already removes the separating comma, so there is no
		# second cleanup pass. There was one, and it used a backreference in
		# awk's sub() — awk has no capture groups, so it wrote the literal
		# text "]\1" into plugins.js and the game would not boot.
		if strip_block "$pj" > "$tmp" && mv "$tmp" "$pj"; then
			step "GigaHack entries removed from js/plugins.js (no backup was present)"
		else
			rm -f "$tmp"
			bad "could not rewrite js/plugins.js — nothing was removed."
			failed=$((failed + 1)); return 1
		fi
	else
		step "js/plugins.js had no GigaHack entries"
	fi

	n=0; stuck=""
	for m in $(modules); do
		f="$root/js/plugins/$m.js"
		[ -f "$f" ] || continue
		if rm -f "$f"; then n=$((n + 1)); else stuck="$stuck $m"; fi
	done
	step "removed $n module files"
	# Harmless to the game now that plugins.js no longer lists them, but said.
	if [ -n "$stuck" ]; then bad "could not remove:$stuck"; fi

	# And anything an interrupted run left behind, which nothing else removes.
	nstray=0
	strays_beside "$pj" | while IFS= read -r f; do [ -n "$f" ] && rm -f "$f"; done
	nstray="$(strays_beside "$pj" | grep -c . || true)"
	if [ "$nstray" -ne 0 ]; then
		bad "$nstray leftover file(s) beside js/plugins.js could not be removed"
	fi
	ok=$((ok + 1))
}

#-----------------------------------------------------------------------------
# Main
#-----------------------------------------------------------------------------
say "GigaHack $VERSION installer"
say ""

# Ask where the games are — and then which of them — when nobody named a
# folder and there is someone to ask: a terminal, or --pick. Verify changes
# nothing, so it never asks; a folder on the command line is an answer
# already; and with no terminal a script or a pipe keeps the old behaviour of
# using every game found next to the installer, said rather than silent.
ASK=0
if [ -z "$TARGETS" ] && [ "$MODE" != verify ]; then
	case "$PICK" in
		yes)  ASK=1 ;;
		auto) if [ -t 0 ]; then ASK=1; fi ;;
	esac
fi

roots=""
if [ -n "$TARGETS" ]; then
	# Newline-only IFS for this loop. The default splits on spaces too, so a
	# game folder with a space in its name — which on macOS is most of them —
	# is torn into three targets, each reported as "not a game folder" while
	# the real one is never tried. The user sees three confident refusals and
	# no install.
	#
	# And no globbing while the list is split: "[RJ01234567] Title", the
	# normal name for a DLsite release, is a one-character bracket class to
	# the shell, and would expand to "R Title" if a folder of that name
	# existed. set -f covers the split only; discovery inside needs globs.
	SAVED_IFS="$IFS"; IFS='
'
	set -f
	for t in $TARGETS; do
		set +f
		[ -n "$t" ] || continue
		if game_root_p "$t"; then
			roots="$roots
$(cd "$t" && pwd)"
		else
			found="$(discover "$t")"
			if [ -n "$found" ]; then roots="$roots
$found"
			else
				bad "$t is not an RPG Maker MV/MZ game folder, and none was found inside it."
				bad "Expected index.html, js/plugins.js and js/plugins/ together."
				skipped=$((skipped + 1))
			fi
		fi
	done
	set +f
	IFS="$SAVED_IFS"
elif [ "$ASK" = 1 ]; then
	ask_folder
else
	roots="$(discover ".")
$(discover "..")"
fi

# Dedupe, preserving order.
roots="$(printf '%s\n' "$roots" | awk 'NF && !seen[$0]++')"

if [ -z "$roots" ]; then
	say "No RPG Maker MV/MZ game folder found."
	say ""
	say "Run this from inside the game folder, or pass the path:"
	say "    $0 /path/to/the/game"
	say ""
	say "The game folder is the one holding index.html next to js/."
	say "On macOS that is usually inside the app bundle:"
	say "    YourGame.app/Contents/Resources/app.nw"
	exit 1
fi

# Which of the games — see ASK above; --pick also asks over named folders.
if [ "$ASK" = 1 ] || { [ "$PICK" = yes ] && [ "$MODE" != verify ]; }; then
	pick_roots
elif [ "$PICK" = auto ] && [ "$MODE" != verify ] && [ -z "$TARGETS" ]; then
	n_found="$(printf '%s\n' "$roots" | grep -c .)"
	say "Found $n_found game(s). No terminal to ask in, so all of them are used —"
	say "pass a folder, or --pick, to choose."
	say ""
fi

printf '%s\n' "$roots" | while IFS= read -r r; do :; done   # no-op; keeps sh happy
OLDIFS="$IFS"; IFS='
'
set -f          # the split only — see the targets loop above
for root in $roots; do
	set +f
	[ -n "$root" ] || continue
	case "$MODE" in
		install)   do_install   "$root" 0 || true ;;
		dryrun)    do_install   "$root" 1 || true ;;
		uninstall) do_uninstall "$root"   || true ;;
		verify)    do_verify    "$root" && ok=$((ok + 1)) || failed=$((failed + 1)) ;;
	esac
	say ""
done
set +f
IFS="$OLDIFS"

say "$MODE: $ok ok, $failed failed, $skipped skipped"
if [ "$MODE" = install ] && [ "$ok" -gt 0 ]; then
	say ""
	say "Launch the game and press the menu key — the default is derived from"
	say "which keys the game's own plugins have already claimed, and the boot"
	say "log names it. If nothing happens, open the developer console and look"
	say "for lines beginning [GigaHack]."
fi
[ "$failed" -eq 0 ]
