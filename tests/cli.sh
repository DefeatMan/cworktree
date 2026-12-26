#!/usr/bin/env bash
# Exercise the standalone command in disposable Git repositories.
set -euo pipefail

unset CWORKTREE_DIR CWORKTREE_CLAUDE_ARGS CWORKTREE_CODEX_ARGS CWORKTREE_DEFER_LAUNCH
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR CDPATH AGENT_EXIT
script=$(cd "$(dirname "$0")/.." && pwd)/cworktree
tmp=$(mktemp -d "${TMPDIR:-/tmp}/cworktree-test.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P)
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null LC_ALL=C
export GIT_AUTHOR_NAME=Tester GIT_COMMITTER_NAME=Tester
export GIT_AUTHOR_EMAIL=test@example.org GIT_COMMITTER_EMAIL=test@example.org

fail() { printf 'FAIL %s — %s\n' "$scenario" "$*" >&2; exit 1; }
equal() { [[ $1 == "$2" ]] || fail "expected <$1>, got <$2>"; }

run() {
	local expected=$1 rc=0
	shift
	"$script" "$@" >"$tmp/out" 2>"$tmp/err" || rc=$?
	out=$(<"$tmp/out")
	err=$(<"$tmp/err")
	[[ $rc == "$expected" ]] || fail "cworktree $* exited $rc (expected $expected)
$out
$err"
}

reject() {
	local message=$1
	shift
	run 1 "$@"
	equal "" "$out"
	[[ $err == *"$message"* ]] || fail "expected <$message> in <$err>"
}

arguments() {
	run 2
	[[ $err == Usage:* ]] || fail 'missing usage'
	reject 'requires an argument' -d
	reject 'invalid effort level' -n x --effort=huge
	reject 'mutually exclusive' -n x -x -c
	reject 'mutually exclusive' -l -D
	reject 'cannot be combined' -D -p x
	reject 'conflicting branch names' a --checkout b
	reject 'conflicting worktree names' a --cd b
	reject 'unknown option' -n -x a --typo
	reject 'cannot parse claude arguments' -n -c '--model "open' a
	reject 'unexpected argument' x HEAD extra
	reject 'invalid worktree name' feat/.Git/x -p
	reject 'empty path segment' feat+/x -p
	reject 'must be relative' -d /outside x -p
	reject 'no such worktree' missing --cd
	[[ ! -e $base ]] || fail 'validation created a worktree'
}

navigation() {
	run 0 feat/a -p
	equal "$base/feat+a" "$out"
	run 0 --dry-run feat/a
	equal "git -C $repo worktree add -b feat/a $base/feat+a HEAD
$base/feat+a" "$out"
	[[ ! -e $base ]] || fail 'preview created a worktree'
	run 0 feat/a
	equal "$base/feat+a" "$out"
	equal feat/a "$(git -C "$base/feat+a" symbolic-ref --short HEAD)"
	run 0 feat/a
	equal "$base/feat+a" "$out"
	equal 1 "$(grep -Fxc '/.claude/worktrees/' .git/info/exclude)"
	run 0 --cd=feat+a
	equal "$base/feat+a" "$out"
	cd "$base/feat+a"
	run 0 --cd ..
	equal "$repo" "$out"
	run 0 beta --no-exclude
	equal "$base/beta" "$out"
	run 0 --list
	equal $'beta\nfeat+a' "$out"
	reject 'you are inside' -D beta feat/a
	[[ -d $base/beta ]] || fail 'partial deletion during validation'
}

relative_base() {
	run 0 -d ./topic-tree task/one
	equal "$repo/topic-tree/task+one" "$out"
	run 0 -d ./topic-tree --list
	equal task+one "$out"
	git check-ignore -q topic-tree/ || fail 'exclude does not match the base'
	CWORKTREE_DIR=./topic-tree// run 0 -D task/one -n
	[[ $err == *"remove $repo/topic-tree/task+one"* ]] || fail 'wrong removal path'
	run 0 -d topic-tree/. --cd task/one
	equal "$repo/topic-tree/task+one" "$out"
	ln -s topic-tree linked
	run 0 -d linked --list
	equal task+one "$out"
	run 0 -d linked/../topic-tree -p task/one
	equal "$repo/topic-tree/task+one" "$out"
	cd "$repo/linked/task+one"
	run 0 -d linked --cd ..
	equal "$repo" "$out"
	cd "$repo"
	run 0 -d ./topic-tree -D task/one
	[[ ! -d $repo/topic-tree/task+one ]] || fail 'worktree was not removed'
}

inside_symlink() {
	run 0 keep
	run 0 current
	mkdir "$base/current/subdir"
	ln -s "$base/current/subdir" "$repo/alias"
	cd "$repo/alias"
	reject 'you are inside' -D keep current
	[[ -d $base/keep && -d $base/current ]] || fail 'deleted through a symlink'
	ln -s "$repo" "$base/current/back"
	cd "$base/current/back"
	reject 'you are inside' -D current -n
	ln -s "$repo" "$base/current/subdir/back"
	echo '/subdir/' >>"$repo/.git/info/exclude"
	echo '/back' >>"$repo/.git/info/exclude"
	cd -L "$repo/alias/back"
	reject 'you are inside' -D keep current -n
	reject 'you are inside' -D keep current
	[[ -d $PWD && -d $base/keep ]] || fail 'deleted through a nested link'
}

linked_deletion() {
	local entry
	mkdir .claude storage
	ln -s ../storage .claude/worktrees
	run 0 keep
	git -c worktree.useRelativePaths=true worktree add -q -b current storage/current HEAD
	run 0 --list
	equal $'current\nkeep' "$out"
	ln -s "$repo" "$base/current/back"
	echo /back >>.git/info/exclude
	cd -L "$base/current/back"
	reject 'you are inside' -D keep current -n
	reject 'you are inside' -D keep current
	[[ -d $PWD && -d $base/keep && -d $base/current ]] || fail 'removed a logical ancestor'
	cd "$repo"
	ln -s storage/current/back here
	mkdir aliases
	ln -s ../here aliases/via
	ln -s "$repo/aliases/via" outer
	for entry in here aliases/via outer; do
		cd -L "$repo/$entry"
		reject 'you are inside' -n -D keep current
		reject 'you are inside' -D keep current
		[[ -d $PWD && -d $base/keep && -d $base/current ]] || fail "broke link $entry"
	done
	if [[ -d $repo/storage/CURRENT ]]; then
		cd -L "$repo/storage/CURRENT"
		reject 'you are inside' -D keep current -n
		reject 'you are inside' -D keep current
		[[ -d $PWD && -d $base/keep && -d $base/current ]] || fail 'case alias lost a worktree'
	fi
}

base_spelling() {
	mkdir storage
	[[ -d STORAGE ]] || return 0
	run 0 -d STORAGE correct
	run 0 -d storage --list
	equal correct "$out"
	run 0 -d storage correct -n
	[[ $err == *'already exists'* ]] || fail 'case alias missed an existing worktree'
	cd STORAGE/CORRECT
	reject 'you are inside' -d storage -D correct
	cd "$repo"
	run 0 -d storage -D correct
	[[ ! -e storage/correct ]] || fail 'alias left the worktree behind'
	git worktree add -q -b old/topic STORAGE/old/topic HEAD
	run 0 -d storage --list
	equal old/topic "$out"
	cd STORAGE/old/topic
	run 0 -d storage --cd ..
	equal "$repo" "$out"
	reject 'you are inside' -d storage -D old/topic
}

linked_base() {
	mock_agents
	mkdir .claude storage
	ln -s ../storage .claude/worktrees
	run 0 feat/a -c
	equal "$repo/storage/feat+a" "$out"
	equal "<claude><$repo><--worktree><feat/a><--name><feat/a>" "$(<"$HOME/launch")"
	cd "$base/feat+a"
	run 0 --list
	equal feat+a "$out"
	cd "$repo"
	run 0 -D feat/a
}

check_terminal_rows() {
	local queries=$1 name line listing
	: >"$HOME/queries"
	# Force the terminal path on both BSD and util-linux script.
	export COLUMNS=20 CLI="$script" LC_ALL=C.UTF-8
	if [[ $OSTYPE == darwin* ]]; then
		listing=$(script -q /dev/null "$script" --list </dev/null)
	else
		# The child shell expands CLI after script allocates the terminal.
		# shellcheck disable=SC2016
		listing=$(SHELL=/bin/sh script -qec '"$CLI" --list' /dev/null </dev/null)
	fi
	for name in task+a task+ab detached distinct feature refs+heads+feature; do
		line=$(grep -F -m1 "$name " <<< "$listing")
		[[ $line == *"$("$REAL_GIT" -C "$base/$name" log -1 --format='%d')"* ]] ||
			fail "wrong decoration for $name in $line"
	done
	[[ $listing == *missing* && $listing == *'other subject 树苗🌱...'* ]] || fail "incomplete list: $listing"
	equal "$queries" "$(grep -cx log "$HOME/queries")"
}

terminal_list() {
	git tag shared
	git update-ref refs/notes/special HEAD
	git worktree add -q -b task/a "$base/task+a" HEAD
	git worktree add -q -b task/ab "$base/task+ab" HEAD
	git worktree add -q -b feature "$base/feature" HEAD
	git -c core.warnAmbiguousRefs=false worktree add -q -b refs/heads/feature "$base/refs+heads+feature" HEAD
	git worktree add -q --detach "$base/detached" HEAD
	git worktree add -q -b distinct "$base/distinct" HEAD
	git -C "$base/distinct" commit -q --allow-empty -m 'other subject 树苗🌱123456789'
	git worktree add -q --detach "$base/missing" HEAD
	mv "$base/missing" "$repo/gone"

	mkdir bin
	REAL_GIT=$(command -v git)
	export REAL_GIT
	cat >bin/git <<'GIT'
#!/bin/sh
printf '%s\n' "$@" >>"$HOME/queries"
exec "$REAL_GIT" "$@"
GIT
	chmod +x bin/git
	export PATH="$repo/bin:$PATH"
	run 0 --list
	equal $'detached\ndistinct\nfeature\nmissing\nrefs+heads+feature\ntask+a\ntask+ab' "$out"
	if grep -qx log "$HOME/queries"; then fail 'piped list read commit messages'; fi
	check_terminal_rows 1
	git config log.decorate full
	check_terminal_rows 1
	git config log.excludeDecoration HEAD
	check_terminal_rows 1
	git config --unset log.excludeDecoration
	git config extensions.worktreeConfig true
	git -C "$base/task+a" config --worktree log.excludeDecoration HEAD
	git -C "$base/task+a" config --worktree log.decorate short
	check_terminal_rows 2
	git -C "$base/task+a" config --worktree log.excludeDecoration refs/heads/feature
	check_terminal_rows 2
	git config -f "$HOME/branch.cfg" log.decorate short
	git config -f "$HOME/branch.cfg" log.excludeDecoration HEAD
	git config 'includeIf.onbranch:feature.path' "$HOME/branch.cfg"
	check_terminal_rows 4
}

shallow_terminal_list() {
	git commit -q --allow-empty -m boundary
	git clone -q --no-local --depth 1 "$repo" "$tmp/shallow"
	repo=$tmp/shallow
	base=$repo/.claude/worktrees
	cd "$repo"
	equal true "$(git rev-parse --is-shallow-repository)"
	git branch grafted
	terminal_list
}

git_dir_aliases() {
	local git_dir
	run 0 feature
	ln -s "$repo" "$repo-link"
	mkdir "$repo/nested"
	for git_dir in "$repo/.git" "$repo-link/.git" "$repo/nested/../.git"; do
		GIT_DIR="$git_dir" run 0 --list
		equal feature "$out"
		GIT_DIR="$git_dir" run 0 feature -n
		equal "$base/feature" "$out"
		GIT_DIR="$git_dir" run 0 -D feature -n
		[[ $err == *"worktree remove $base/feature"* ]] || fail "wrong removal path for $git_dir"
	done
	cd "$repo/nested"
	GIT_DIR=../.git run 0 --list
	equal feature "$out"
	GIT_DIR=../.git run 0 feature -n
	equal "$base/feature" "$out"
	cd "$tmp"
	GIT_DIR="$repo-link/.git" run 0 --list
	equal feature "$out"
	GIT_DIR="$repo-link/.git" run 0 --cd ..
	equal "$repo" "$out"
	cd "$repo"
	GIT_COMMON_DIR=.git run 0 another
	equal "$base/another" "$out"
	equal another "$(git -C "$base/another" symbolic-ref --short HEAD)"
}

separate_git_dir() {
	local metadata="$tmp/storage/metadata.git"
	mkdir "$tmp/storage" "$repo/src"
	git init -q --separate-git-dir="$metadata" .
	cd src
	run 0 -p feat/a
	equal "$base/feat+a" "$out"
	run 0 feat/a
	equal "$base/feat+a" "$out"
	grep -Fxq '/.claude/worktrees/' "$metadata/info/exclude" || fail 'missing shared exclude'
	[[ ! -e $tmp/storage/.claude ]] || fail 'created worktrees beside Git metadata'
	cd "$base/feat+a"
	run 0 --cd ..
	equal "$repo" "$out"
	run 0 sibling -d 'custom trees'
	equal "$repo/custom trees/sibling" "$out"
	cd "$repo/custom trees/sibling"
	run 0 --list
	equal feat+a "$out"
	run 0 -D feat/a
	[[ ! -d $base/feat+a ]] || fail 'failed to remove worktree'

	git worktree add -q --detach "$tmp/outside" HEAD
	cd "$tmp/outside"
	reject 'cannot locate the main checkout' misplaced
	[[ ! -e $tmp/storage/.claude ]] || fail 'wrote to the wrong directory'
	git init -q "$tmp/unrelated"
	git config core.worktree "$tmp/unrelated"
	reject 'cannot locate the main checkout' misplaced
	cd "$repo"
	reject 'cannot locate the main checkout' misplaced
	[[ ! -e $tmp/unrelated/.claude ]] || fail 'wrote to another repository'
	cd "$tmp/outside"
	git config core.worktree "$repo"
	run 0 --cd ..
	equal "$repo" "$out"

	# The separate metadata may itself be named .git, above the checkout.
	git init -q --separate-git-dir="$tmp/parent/.git" "$tmp/parent/checkout"
	cd "$tmp/parent/checkout"
	run 0 --cd ..
	equal "$PWD" "$out"
}

explicit_git_file() {
	local metadata="$tmp/explicit/metadata.git"
	mkdir "$tmp/explicit" src
	git init -q --separate-git-dir="$metadata" .
	cd src
	GIT_DIR="$repo/.git" run 0 feature
	equal "$base/feature" "$out"
	[[ ! -e $PWD/.claude && ! -e $tmp/explicit/.claude ]] || fail 'used caller or metadata directory'
	GIT_DIR=../.git run 0 --list
	equal feature "$out"
	GIT_DIR="$metadata" run 0 --cd ..
	equal "$repo" "$out"
	cd "$tmp"
	GIT_DIR="$metadata" reject 'cannot locate the main checkout' misplaced
	cd "$repo"
	run 0 --list
	equal feature "$out"
}

external_checkout() {
	local tracked=$'tracked file\nwith spaces'
	git worktree add -q --detach "$tmp/external" HEAD
	cd "$tmp/external"
	reject 'cannot locate the main checkout' misplaced
	[[ ! -e $base ]] || fail 'created a directory in an ambiguous checkout'

	touch "$repo/$tracked"
	git -C "$repo" add -- "$tracked"
	git -C "$repo" commit -qm tracked
	run 0 feature
	equal "$base/feature" "$out"
	run 0 --list
	equal feature "$out"
	run 0 -D feature
	rm "$repo/$tracked"
	reject 'cannot locate the main checkout' misplaced
	git config core.worktree "$repo"
	run 0 --cd ..
	equal "$repo" "$out"
}

external_separate_git_dir() {
	local storage="$tmp/separate"
	mkdir "$storage"
	git init -q --separate-git-dir="$storage/.git" .
	touch tracked "$storage/untracked"
	git add tracked
	git commit -qm tracked
	git worktree add -q --detach "$tmp/linked" HEAD
	cd "$tmp/linked"
	reject 'cannot locate the main checkout' misplaced
	[[ ! -e $storage/.claude ]] || fail 'wrote beside separate .git'
	if git show-ref --verify --quiet refs/heads/misplaced; then fail 'created misplaced branch'; fi
	git config core.worktree "$repo"
	run 0 feature
	equal "$base/feature" "$out"
	cd "$repo"
	run 0 --list
	equal feature "$out"
}

sibling_worktree() {
	local parent="$tmp/sibling layout"
	git init -q --separate-git-dir="$parent/.git" "$parent/checkout"
	cd "$parent/checkout"
	git commit -qm initial --allow-empty
	git worktree add -q --detach "$parent/neighbor" HEAD
	cd "$parent/neighbor"
	reject 'cannot locate the main checkout' misplaced
	GIT_DIR="$parent/.git" reject 'cannot locate the main checkout' misplaced
	GIT_DIR=.git reject 'cannot locate the main checkout' misplaced
	[[ ! -e $parent/.claude ]] || fail 'created a tree in the metadata parent'
	if git show-ref --verify --quiet refs/heads/misplaced; then fail 'created misplaced branch'; fi
	git config core.worktree "$parent/checkout"
	run 0 sibling
	equal "$parent/checkout/.claude/worktrees/sibling" "$out"
	cd "$parent/checkout"
	run 0 --list
	equal sibling "$out"
}

configured_checkout() {
	local parent="$tmp/configured layout"
	git init -q --separate-git-dir="$parent/.git" "$parent/checkout"
	cd "$parent/checkout"
	git commit -qm initial --allow-empty
	git config core.worktree "$PWD"
	GIT_DIR="$parent/.git" run 0 explicit
	equal "$PWD/.claude/worktrees/explicit" "$out"
	[[ ! -e $parent/.claude ]] || fail 'ignored core.worktree'
	run 0 --list
	equal explicit "$out"
	cd "$tmp"
	GIT_DIR="$parent/.git" run 0 --cd ..
	equal "$parent/checkout" "$out"
	cd "$parent/checkout"
	git config --unset core.worktree
	mkdir src
	cd src
	GIT_DIR="$parent/.git" run 0 --cd ..
	equal "$parent/checkout" "$out"
}

branches() {
	git branch existing
	git tag start
	git commit --allow-empty -qm second
	reject 'not an existing local branch' --checkout missing
	reject 'already checked out' --checkout "$(git symbolic-ref --short HEAD)"
	run 0 existing --checkout
	equal "$base/existing" "$out"
	equal "$(git rev-parse start)" "$(git -C "$base/existing" rev-parse HEAD)"
	run 0 existing -D
	run 0 existing
	equal "$(git rev-parse start)" "$(git -C "$base/existing" rev-parse HEAD)"
	run 0 -D existing
	run 0 -B existing
	equal "$(git rev-parse HEAD)" "$(git rev-parse existing)"
	run 0 --detach review start -d 'other trees/' --no-exclude
	equal "$repo/other trees/review" "$out"
	equal HEAD "$(git -C 'other trees/review' rev-parse --abbrev-ref HEAD)"
	equal "$(git rev-parse start)" "$(git -C 'other trees/review' rev-parse HEAD)"
	CWORKTREE_DIR='other trees' run 0 -l
	equal review "$out"
	if git check-ignore -q 'other trees/'; then fail '--no-exclude ignored'; fi
}

remote_branch() {
	git branch feature
	git remote add origin "$repo"
	reject 'cannot resolve' topic origin/feature --no-fetch
	run 0 topic origin/feature
	equal "$base/topic" "$out"
	equal origin/feature "$(git rev-parse --abbrev-ref 'topic@{upstream}')"
}

deletion() {
	run 0 a/b
	run 0 c
	reject 'no such worktree' a/b c -D missing
	run 0 -D a/b a+b c -n -f -f
	[[ $err == *"remove --force --force $base/a+b"* ]] || fail 'missing second --force'
	run 0 -l
	equal $'a+b\nc' "$out"
	touch "$base/a+b/untracked"
	reject '1 of 2 worktrees' -D a/b a+b c
	[[ -d $base/a+b && ! -e $base/c ]] || fail 'failed deletion stopped the batch'
	run 0 -D -f a+b
	git show-ref --verify --quiet refs/heads/a/b || fail 'branch was deleted'
	run 0 legacy/nested
	git worktree add -q --detach "$base/legacy/nested" HEAD
	run 0 --cd legacy/nested
	equal "$base/legacy/nested" "$out"
	run 0 --delete=legacy/nested
	[[ ! -d $base/legacy ]] || fail 'empty parent left behind'
	run 0 --cd legacy/nested
	equal "$base/legacy+nested" "$out"
	run 0 -D legacy/nested
	run 0 stale
	mv "$base/stale" "$repo/gone"
	run 0 -D -n
	run 0 -l
	equal stale "$out"
	run 0 --delete
	run 0 -l
	equal "" "$out"
	run 0 keep
	git worktree add -q --detach "$base/trailing " HEAD
	reject 'no such worktree' -D keep trailing
	[[ -d $base/keep ]] || fail 'a partial path validated a deletion batch'
}

multiline_registration() {
	local entry prefix
	run 0 keep
	for entry in $'fold\nHEAD detail' $'split\nname' $'extra\nbranch refs/heads/topic'; do
		git worktree add -q --detach "$base/$entry" HEAD
		prefix=${entry%%$'\n'*}
		reject 'no such worktree' -D "$prefix" -n
		reject 'no such worktree' -D "$prefix"
		reject 'no such worktree' -n -D keep "$prefix"
		reject 'no such worktree' -D keep "$prefix"
		[[ -d $base/keep && -d $base/$entry ]] || fail 'a multiline path validated a deletion batch'
		run 0 --list
		equal keep "$out"
	done
	run 0 -D keep
	run 0 --list
	equal "" "$out"
	git branch topic
	run 0 --checkout topic
	equal "$base/topic" "$out"
}

mock_agents() {
	mkdir "$repo/bin"
	cat >bin/claude <<'AGENT'
#!/usr/bin/env bash
printf '<%s>' "${0##*/}" "$PWD" "$@" >"$HOME/launch"
exit "${AGENT_EXIT:-0}"
AGENT
	chmod +x bin/claude
	ln -s claude bin/codex
	export PATH="$repo/bin:$PATH"
}

sessions() {
	mock_agents
	export CWORKTREE_CLAUDE_ARGS='--model "with spaces"' CWORKTREE_CODEX_ARGS=--search
	run 0 -n feat/a -x --max
	[[ ! -e $HOME/launch ]] || fail 'dry run launched a session'
	run 0 feat/a --high -- fix this
	equal "<claude><$repo><--worktree><feat/a><--name><feat/a><--effort><high><--model><with spaces><fix this>" "$(<"$HOME/launch")"
	run 0 --max -x feat+a
	equal "<codex><$base/feat+a><-c><model_reasoning_effort=\"max\"><--search>" "$(<"$HOME/launch")"
	run 0 feat/a -x '--model "a b"' --cd -- 'literal *'
	equal "<codex><$base/feat+a><--model><a b><literal *>" "$(<"$HOME/launch")"
	run 0 -d other --claude= feat/a -f
	equal "<claude><$repo/other/feat+a>" "$(<"$HOME/launch")"

	# Parser variable names must not shadow exported values in flags.
	# shellcheck disable=SC2016
	local profile='--profile "$agent"' model='--model "$value"' label='--name "$words"'
	export agent=review value='model with spaces' words='code review'
	run 0 feat/a -x "$profile"
	equal "<codex><$base/feat+a><--profile><review>" "$(<"$HOME/launch")"
	run 0 feat/a "--codex=$profile"
	equal "<codex><$base/feat+a><--profile><review>" "$(<"$HOME/launch")"
	CWORKTREE_CODEX_ARGS="$profile" run 0 feat/a -x
	equal "<codex><$base/feat+a><--profile><review>" "$(<"$HOME/launch")"
	run 0 feat/a "--codex=$model"
	equal "<codex><$base/feat+a><--model><model with spaces>" "$(<"$HOME/launch")"
	run 0 --cd .. -c "$label"
	equal "<claude><$repo><--name><code review>" "$(<"$HOME/launch")"
}

agent_quoting() {
	mock_agents
	export AGENT='review' word='a b' quote='c"d' empty='' ARG_ENV='AGENT=wrong'
	# shellcheck disable=SC2016
	run 0 --cd .. -x '--profile "$AGENT" --model ${word} --name "$quote" "$empty" "" a\ b pre" mid "post *'
	equal "<codex><$repo><--profile><review><--model><a b><--name><c\"d><><><a b><pre mid post><*>" "$(<"$HOME/launch")"
	# shellcheck disable=SC2016
	run 0 --cd .. -c '--name '\''$word'\'' "\$word" "a\"b" "c\q"'
	equal "<claude><$repo><--name><\$word><\$word><a\"b><c\q>" "$(<"$HOME/launch")"
	run 0 --cd .. -x '--name "评审 模式"'
	equal "<codex><$repo><--name><评审 模式>" "$(<"$HOME/launch")"
	# An expanded value is data, even if it looks like a command.
	# shellcheck disable=SC2016
	export word='$(touch marker)'
	# shellcheck disable=SC2016
	run 0 --cd .. -x '--name "$word"'
	equal "<codex><$repo><--name><$word>" "$(<"$HOME/launch")"
	[[ ! -e marker ]] || fail 'executed variable contents'
}

unsafe_args() {
	mock_agents
	unset CWORKTREE_UNSET_TEST
	# shellcheck disable=SC2016
	local substitution='--name "$(touch marker)"'
	run 1 -n unsafe -x "$substitution"
	[[ ! -e marker ]] || fail 'executed a substitution during preview'
	reject 'cannot parse claude arguments' unsafe -c "$substitution"
	CWORKTREE_CODEX_ARGS="$substitution" reject "cannot parse \$CWORKTREE_CODEX_ARGS" unsafe -x
	# shellcheck disable=SC2016
	for arg in '`touch marker`' '<(touch marker)' '$((1 + 2))' '${word:-fallback}' '${array[0]}' '$CWORKTREE_UNSET_TEST' \
			'--name "open' "--name \\" '--name value; touch marker'; do
		reject 'cannot parse codex arguments' unsafe "--codex=$arg"
	done
	[[ ! -e marker && ! -e $base ]] || fail 'rejected arguments had side effects'
}

index_ownership() {
	mkdir bin
	cat >bin/codex <<'AGENT'
#!/usr/bin/env bash
set -eu
[[ -z ${GIT_INDEX_FILE-} ]]
test -f "$(git rev-parse --git-path index)"
git status --porcelain >"$HOME/agent-status"
AGENT
	chmod +x bin/codex
	export PATH="$repo/bin:$PATH"
	echo committed >tracked
	git add tracked
	git commit -qm tracked
	echo uncommitted >tracked
	touch pending
	git add pending
	local before
	before=$(git ls-files --stage)
	export GIT_INDEX_FILE="$repo/.git/index"
	run 0 feature -x
	equal "$before" "$(git ls-files --stage)"
	equal uncommitted "$(<tracked)"
	equal committed "$(<"$base/feature/tracked")"
	equal '' "$(<"$HOME/agent-status")"
	run 0 -D feature
	equal "$before" "$(git ls-files --stage)"
}

external_index() {
	local storage="$tmp/index storage" index before
	mkdir "$storage"
	git init -q --separate-git-dir="$storage/.git" .
	git worktree add -q --detach "$tmp/index caller" HEAD
	cd "$tmp/index caller"
	touch stray "$storage/stray"
	git add stray
	before=$(git ls-files --stage)
	index=$(git rev-parse --git-path index)
	GIT_INDEX_FILE="$index" reject 'cannot locate the main checkout' misplaced
	[[ ! -e $storage/.claude ]] || fail 'used a linked index to identify the main checkout'
	if git show-ref --verify --quiet refs/heads/misplaced; then fail 'created misplaced branch'; fi
	equal "$before" "$(git ls-files --stage)"
}

explicit_agent_root() {
	local root="$repo/inner" metadata="$repo/metadata.git" shell
	mkdir bin
	cat >bin/claude <<'AGENT'
#!/usr/bin/env bash
git rev-parse --show-toplevel >"$HOME/agent-root"
AGENT
	chmod +x bin/claude
	export PATH="$repo/bin:$PATH"
	git init -q --separate-git-dir="$metadata" "$root"
	cd "$root"
	git commit -qm inner --allow-empty
	# Only the explicit Git variables identify this checkout inside another repo.
	rm .git
	export GIT_DIR="$metadata" GIT_WORK_TREE="$root"
	run 0 feature -c
	equal "$root" "$(<"$HOME/agent-root")"
	run 0 --cd feature -c
	equal "$root" "$(<"$HOME/agent-root")"
	mkdir src
	cd src
	export GIT_DIR=../../metadata.git GIT_WORK_TREE=..
	for shell in bash zsh; do
		command -v "$shell" >/dev/null || continue
		rm "$HOME/agent-root"
		"$shell" -s -- "$script" "$shell" <<-'WRAPPER'
			eval "$("$1" --shell-init "$2")"
			cworktree --cd feature -c
		WRAPPER
		equal "$root" "$(<"$HOME/agent-root")"
	done
}

agent_checkout() {
	local shell
	mkdir bin
	cat >bin/codex <<'AGENT'
#!/usr/bin/env bash
git symbolic-ref --short HEAD >"$HOME/agent-branch"
AGENT
	chmod +x bin/codex
	export PATH="$repo/bin:$PATH"
	GIT_DIR="$repo/.git" run 0 feature -x
	equal feature "$(<"$HOME/agent-branch")"
	[[ $err == *'branch: feature'* ]] || fail 'reported the wrong checkout branch'
	for shell in bash zsh; do
		command -v "$shell" >/dev/null || continue
		rm "$HOME/agent-branch"
		GIT_DIR="$repo/.git" "$shell" -s -- "$script" "$shell" "$repo" <<-'WRAPPER'
			eval "$("$1" --shell-init "$2")"
			cworktree --cd feature -x || exit 1
			[[ $GIT_DIR == "$3/.git" ]]
		WRAPPER
		equal feature "$(<"$HOME/agent-branch")"
	done
}

shell_sessions() {
	mock_agents
	local shell prompt wrapper="$repo/bin/it's cworktree"
	ln -s "$script" "$wrapper"
	prompt=$'it\'s literal *\t%09\n$(touch marker)\n__cworktree_launch__ echo 1\n'
	for shell in bash zsh; do
		command -v "$shell" >/dev/null || continue
		rm -f "$HOME/launch"
		"$shell" -s -- "$wrapper" "$shell" "$prompt" "$base" "$repo" <<-'WRAPPER'
			eval "$("$1" --shell-init "$2")"
			cworktree --cd missing 2>/dev/null && exit 1
			[[ $PWD == "$5" ]] || exit 1
			cworktree feat/a --cd -x '--search "" "two words"' -- "$3" || exit 1
			[[ $PWD == "$4/feat+a" ]] || exit 1
			cworktree --cd .. && [[ $PWD == "$5" ]]
		WRAPPER
		equal "<codex><$base/feat+a><--search><><two words><$prompt>" "$(<"$HOME/launch")"
		[[ ! -e marker && ! -e $base/feat+a/marker ]] || fail 'executed prompt text'
		AGENT_EXIT=23 "$shell" -s -- "$wrapper" "$shell" "$base" <<-'WRAPPER'
			eval "$("$1" --shell-init "$2")"
			cworktree feat/a --cd -c
			[[ $? == 23 && $PWD == "$3/feat+a" ]]
		WRAPPER
		equal "<claude><$repo><--worktree><feat/a><--name><feat/a>" "$(<"$HOME/launch")"
	done
}

completion() {
	run 0 feat/a
	eval "$("$script" --shell-init bash)"
	COMP_WORDS=(cworktree --cd=fe)
	COMP_CWORD=1
	_cworktree
	equal --cd=feat+a "${COMPREPLY[*]}"
	COMP_WORDS=(cworktree --checkout fe)
	COMP_CWORD=2
	_cworktree
	equal feat/a "${COMPREPLY[*]}"
	COMP_WORDS=(cworktree -D other fe)
	COMP_CWORD=3
	_cworktree
	equal feat+a "${COMPREPLY[*]}"

	command -v zsh >/dev/null || return 0
	local choices
	choices=$(zsh -f -s -- "$script" <<-'ZSH'
		# Capture the array Zsh would normally display in the line editor.
		compdef() { :; }
		compadd() { print -rl -- "${(@P)2}"; }
		eval "$("$1" --shell-init zsh)"
		words=(cworktree -D other '')
		CURRENT=4
		_cworktree
	ZSH
	)
	equal feat+a "$choices"
}

# Fail fast inside each scenario, but report all independent failures.
status=0
set +e
for scenario in arguments navigation git_dir_aliases separate_git_dir explicit_git_file \
	external_checkout external_separate_git_dir sibling_worktree configured_checkout \
	relative_base inside_symlink linked_base linked_deletion base_spelling terminal_list \
	shallow_terminal_list branches remote_branch deletion multiline_registration \
	index_ownership external_index explicit_agent_root \
	sessions agent_quoting unsafe_args agent_checkout shell_sessions completion; do
	(
		set -e
		export HOME="$tmp/$scenario.home"
		export XDG_CONFIG_HOME="$HOME/.config"
		mkdir -p "$HOME"
		repo="$tmp/$scenario repo"
		base=$repo/.claude/worktrees
		git init -q "$repo"
		cd "$repo"
		git commit -qm initial --allow-empty
		"$scenario"
		printf 'ok %s\n' "$scenario"
	)
	rc=$?
	if (( rc )); then status=1; fi
done
(( status == 0 ))
