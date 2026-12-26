#!/usr/bin/env bash
# Exercise the standalone command in disposable Git repositories.
set -euo pipefail

unset CWORKTREE_DIR CWORKTREE_CLAUDE_ARGS CWORKTREE_CODEX_ARGS CWORKTREE_DEFER_LAUNCH
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR CDPATH
script=$(cd "$(dirname "$0")/.." && pwd)/cworktree
tmp=$(mktemp -d "${TMPDIR:-/tmp}/cworktree-test.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P)
export HOME="$tmp/home" GIT_CONFIG_NOSYSTEM=1 LC_ALL=C
export GIT_CONFIG_GLOBAL=/dev/null XDG_CONFIG_HOME="$HOME/.config"
export GIT_AUTHOR_NAME=Tester GIT_COMMITTER_NAME=Tester
export GIT_AUTHOR_EMAIL=test@example.org GIT_COMMITTER_EMAIL=test@example.org
mkdir -p "$HOME"

fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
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
	equal "$base/feat+a" "${out##*$'\n'}"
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
	run 0 --list
	equal $'beta\nfeat+a' "$out"
	reject 'you are inside' -D beta feat/a
	[[ -d $base/beta ]] || fail 'partial deletion during validation'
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
}

branches() {
	git branch existing
	git tag start
	git commit --allow-empty -qm second
	reject 'not an existing local branch' --checkout missing
	reject 'already checked out' --checkout "$(git symbolic-ref --short HEAD)"
	run 0 existing --checkout
	equal "$(git rev-parse start)" "$(git -C "$base/existing" rev-parse HEAD)"
	run 0 existing -D
	run 0 existing
	equal "$(git rev-parse start)" "$(git -C "$base/existing" rev-parse HEAD)"
	run 0 -D existing
	run 0 -B existing
	equal "$(git rev-parse HEAD)" "$(git rev-parse existing)"
	run 0 --detach review start -d 'other trees/' --no-exclude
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
}

sessions() {
	mkdir "$repo/bin"
	cat >bin/claude <<'AGENT'
#!/usr/bin/env bash
printf '<%s>' "${0##*/}" "$PWD" "$@" >"$HOME/launch"
AGENT
	chmod +x bin/claude
	ln -s claude bin/codex
	export PATH="$repo/bin:$PATH"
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

	# The child shell must expand these references from its environment.
	# shellcheck disable=SC2016
	local profile='--profile "$agent"' model='--model "$value"' label='--name "$words"'
	export agent=review value='model with spaces' words='code review'
	run 0 feat/a -x "$profile"
	equal "<codex><$base/feat+a><--profile><review>" "$(<"$HOME/launch")"
	CWORKTREE_CODEX_ARGS="$profile" run 0 feat/a -x
	equal "<codex><$base/feat+a><--profile><review>" "$(<"$HOME/launch")"
	run 0 feat/a "--codex=$model"
	equal "<codex><$base/feat+a><--model><model with spaces>" "$(<"$HOME/launch")"
	run 0 --cd .. -c "$label"
	equal "<claude><$repo><--name><code review>" "$(<"$HOME/launch")"

	local shell
	for shell in bash zsh; do
		command -v "$shell" >/dev/null || continue
		rm -f "$HOME/launch"
		"$shell" -s -- "$script" "$shell" "it's literal *" "$base" "$repo" <<-'WRAPPER'
			eval "$("$1" --shell-init "$2")"
			cworktree feat/a --cd -x -- "$3" || exit 1
			[[ $PWD == "$4/feat+a" ]] || exit 1
			cworktree --cd .. && [[ $PWD == "$5" ]]
		WRAPPER
		equal "<codex><$base/feat+a><--search><it's literal *>" "$(<"$HOME/launch")"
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

for scenario in arguments navigation git_dir_aliases branches remote_branch deletion sessions completion; do
	(
		repo="$tmp/$scenario repo"
		base=$repo/.claude/worktrees
		git init -q "$repo"
		cd "$repo"
		git commit -qm initial --allow-empty
		"$scenario"
		printf 'ok %s\n' "$scenario"
	)
done
