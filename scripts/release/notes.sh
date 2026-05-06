#!/usr/bin/env bash
# Usage: notes.sh [<version>]
# Generates a markdown release-notes draft from `git log <last-tag>..HEAD`,
# grouped by conventional-commit type. Prints to stdout.
#
# If no prior tag matching v* exists, lists every commit since the root.

source "$(dirname "$0")/lib/log.sh"

cd "$(repo_root)"

VERSION="${1:-}"

last_tag=$(git describe --tags --match 'v*' --abbrev=0 2>/dev/null || true)
if [[ -z "$last_tag" ]]; then
  range="HEAD"
  log_info "no prior v* tag found; listing all commits"
else
  range="${last_tag}..HEAD"
  log_info "range: $range"
fi

# bash 3.2 compat: no mapfile; use while-read into indexed array
commits=()
while IFS= read -r line; do
  commits+=("$line")
done < <(git log --no-merges --pretty=tformat:"%h %s" "$range")

if (( ${#commits[@]} == 0 )); then
  log_warn "no commits in range; release notes will be empty"
fi

feat=(); fix=(); refactor=(); perf=(); docs=(); tests=(); chore=(); other=()

# bash 3.2 compat: store regex in variable to avoid inline-paren parse error
CC_RE="^([a-z]+)(\([^)]+\))?:[[:space:]](.*)$"

for line in "${commits[@]}"; do
  hash="${line%% *}"
  subj="${line#* }"
  [[ "$subj" == release:* ]] && continue
  if [[ "$subj" =~ $CC_RE ]]; then
    type="${BASH_REMATCH[1]}"
    bullet="- $subj ($hash)"
    case "$type" in
      feat)        feat+=("$bullet") ;;
      fix)         fix+=("$bullet") ;;
      refactor)    refactor+=("$bullet") ;;
      perf)        perf+=("$bullet") ;;
      docs)        docs+=("$bullet") ;;
      test)        tests+=("$bullet") ;;
      chore|build) chore+=("$bullet") ;;
      *)           other+=("$bullet") ;;
    esac
  else
    other+=("- $subj ($hash)")
  fi
done

if [[ -n "$VERSION" ]]; then
  printf "## What's new in %s\n\n" "$VERSION"
else
  printf "## What's new\n\n"
fi

emit_section() {
  local title="$1"; shift
  if (( $# > 0 )); then
    printf "### %s\n\n" "$title"
    printf "%s\n" "$@"
    printf "\n"
  fi
}

emit_section "Features"     "${feat[@]+"${feat[@]}"}"
emit_section "Fixes"        "${fix[@]+"${fix[@]}"}"
emit_section "Refactor"     "${refactor[@]+"${refactor[@]}"}"
emit_section "Performance"  "${perf[@]+"${perf[@]}"}"
emit_section "Tests"        "${tests[@]+"${tests[@]}"}"
emit_section "Docs"         "${docs[@]+"${docs[@]}"}"
emit_section "Chore"        "${chore[@]+"${chore[@]}"}"
emit_section "Other"        "${other[@]+"${other[@]}"}"

# Total count
total=$(( ${#feat[@]} + ${#fix[@]} + ${#refactor[@]} + ${#perf[@]} + ${#tests[@]} + ${#docs[@]} + ${#chore[@]} + ${#other[@]} ))
if (( total == 0 )); then
  printf "_No changes since last tag._\n"
fi
