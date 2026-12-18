#!/usr/bin/env bash
# Git hook installation and readiness checks.

HOOKS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOKS_DIR="$HOOKS_LIB_DIR/../hooks"
HOOK_LIBRARIES=(common.sh readable-state.sh encryption.sh names.sh obfuscate.sh suppress.sh)

_render_notes_hook_template() {
  local template="$1" notes_dir="$2" quoted_dir
  # Quote first for the Bash assignment, then for the sed replacement.
  quoted_dir=$(printf '%q' "$notes_dir" | sed 's/[&|\\]/\\&/g') || return 1
  sed "s|__NOTES_DIR__|$quoted_dir|g" "$template"
}

_active_git_hooks_dir() {
  local repo_root hooks_dir
  repo_root=$(git -C "$TARGET_DIR" rev-parse --show-toplevel) || return 1
  hooks_dir=$(git -C "$TARGET_DIR" rev-parse --git-path hooks) || return 1
  case "$hooks_dir" in
    /*) printf '%s\n' "$hooks_dir" ;;
    *) printf '%s/%s\n' "$repo_root" "$hooks_dir" ;;
  esac
}

# Publish complete files in the active hooks directory. Reinstalling from a
# different account must not require chmod on the first installer's files.
install_notes_hooks() (
  set -euo pipefail
  local notes_dir="${1:-notes}" hooks_dir staging library hook fragment
  hooks_dir=$(_active_git_hooks_dir)
  mkdir -p "$hooks_dir/notes"
  staging=$(mktemp -d "$hooks_dir/.notes-install.XXXXXX")
  trap 'rm -rf "$staging"' EXIT

  for library in ${HOOK_LIBRARIES[@]+"${HOOK_LIBRARIES[@]}"}; do
    cp "$HOOKS_LIB_DIR/$library" "$staging/$library"
  done
  chmod 644 "$staging"/*.sh
  mv -f "$staging"/*.sh "$hooks_dir/notes/"

  for hook in pre-commit post-commit post-merge post-checkout; do
    mkdir -p "$hooks_dir/$hook.d"
    cp "$HOOKS_DIR/dispatcher" "$staging/$hook"
    chmod 755 "$staging/$hook"
    mv -f "$staging/$hook" "$hooks_dir/$hook"
  done

  for fragment in encryption obfuscation verify-double-tracking; do
    _render_notes_hook_template "$HOOKS_DIR/$fragment.template" "$notes_dir" > "$staging/$fragment"
    chmod 755 "$staging/$fragment"
    mv -f "$staging/$fragment" "$hooks_dir/pre-commit.d/$fragment"
  done

  for hook in post-commit post-merge post-checkout; do
    _render_notes_hook_template "$HOOKS_DIR/$hook-deobfuscate.template" "$notes_dir" > "$staging/deobfuscation"
    chmod 755 "$staging/deobfuscation"
    mv -f "$staging/deobfuscation" "$hooks_dir/$hook.d/deobfuscation"
  done
)

required_pre_commit_hooks_ready() {
  local notes_dir="${1:-notes}" hooks_dir library fragment installed
  hooks_dir=$(_active_git_hooks_dir) || return 1
  [ -x "$hooks_dir/pre-commit" ] || return 1
  cmp -s "$HOOKS_DIR/dispatcher" "$hooks_dir/pre-commit" || return 1

  for library in ${HOOK_LIBRARIES[@]+"${HOOK_LIBRARIES[@]}"}; do
    cmp -s "$HOOKS_LIB_DIR/$library" "$hooks_dir/notes/$library" || return 1
  done
  for fragment in encryption obfuscation verify-double-tracking; do
    installed="$hooks_dir/pre-commit.d/$fragment"
    [ -x "$installed" ] || return 1
    _render_notes_hook_template "$HOOKS_DIR/$fragment.template" "$notes_dir" \
      | cmp -s - "$installed" || return 1
  done
}

# Install the manifest merge driver.
# Configures git to use our custom merge driver for .manifest files.
install_manifest_merge_driver() {
  local notes_dir="${1:-notes}"
  local gitattributes="$TARGET_DIR/.gitattributes"

  # Resolve the driver through the stable notes shim instead of pinning setup to
  # one installed package path. The task wrapper handles git's relative paths.
  git -C "$TARGET_DIR" config merge.manifest.name "Union merge driver for notes manifest"
  git -C "$TARGET_DIR" config merge.manifest.driver "notes merge-driver %O %A %B"

  # Add .gitattributes entry if not already present
  local pattern="$notes_dir/.manifest merge=manifest"
  if ! grep -qF "$pattern" "$gitattributes" 2>/dev/null; then
    echo "$pattern" >> "$gitattributes"
  fi
}
