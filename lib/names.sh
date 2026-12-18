#!/usr/bin/env bash
# Filename operations shared by the CLI and installed Git hooks.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
source "$NOTES_LIB_DIR/obfuscate.sh"
source "$NOTES_LIB_DIR/suppress.sh"

# Start from the index, not the working manifest. Preserve earlier selections
# from notes stage and add only mappings needed by this plan.
_stage_scoped_manifest() {
  local repo="$1" manifest="$2" renamed="$3" workspace="$4"
  local indexed="$workspace/indexed" staged="$workspace/staged" blob

  if ! git -C "$repo" cat-file --filters ":$manifest" > "$indexed" 2>/dev/null; then
    : > "$indexed"
  fi

  # Avoid rewriting an already complete manifest just to change its order.
  if awk -F '\t' -v renamed="$renamed" '
    FILENAME != renamed { entries[$1 FS $2] = 1; next }
    !(($2 FS $1) in entries) { missing = 1 }
    END { exit missing ? 1 : 0 }
  ' "$indexed" "$renamed"; then
    return 0
  fi

  awk -F '\t' -v renamed="$renamed" '
    FILENAME == renamed {
      target_ids[$2] = 1
      target_names[$1] = 1
      print $2 FS $1
      next
    }
    !(($1 in target_ids) || ($2 in target_names)) { print }
  ' "$renamed" "$indexed" | sort -t$'\t' -k2 > "$staged"

  blob=$(git -C "$repo" hash-object -w --path="$manifest" "$staged")
  git -C "$repo" update-index --add --cacheinfo 100644 "$blob" "$manifest"
}

# The CLI plans from disk; pre-commit plans from the index. Both validate the
# entire plan before clearing suppression or renaming any files.
obfuscate_and_stage() (
  set -euo pipefail
  local repo="$1" notes_dir="$2" plan="$3" scope="$4"
  local abs_notes_dir="$repo/$notes_dir" scoped=false
  local workspace renamed kind id relpath status=0
  local known_ids=() obfuscated_paths=() readable_paths=()

  workspace=$(mktemp -d)
  trap 'rm -rf "$workspace"' EXIT
  renamed="$workspace/renamed"

  case "$scope" in
    scoped)
      scoped=true
      while IFS=$'\t' read -r kind id relpath; do
        [ "$kind" = known ] && known_ids+=("$id")
      done < "$plan"
      if [ ${#known_ids[@]} -gt 0 ]; then
        clear_status_suppression "$abs_notes_dir" ${known_ids[@]+"${known_ids[@]}"}
      fi
      ;;
    full) clear_status_suppression "$abs_notes_dir" ;;
    *) echo "Error: invalid obfuscation scope: $scope" >&2; return 1 ;;
  esac

  apply_obfuscation_plan "$abs_notes_dir" "$plan" "$scoped" > "$renamed" || status=$?
  if [ "$status" -eq 2 ]; then
    echo "Nothing to obfuscate."
    return 0
  elif [ "$status" -ne 0 ]; then
    echo "Error: obfuscation failed" >&2
    return "$status"
  fi

  while IFS=$'\t' read -r relpath id; do
    obfuscated_paths+=("$notes_dir/$id")
    readable_paths+=("$notes_dir/$relpath")
    echo "  $relpath → $id"
  done < "$renamed"

  git -C "$repo" add --sparse -- ${obfuscated_paths[@]+"${obfuscated_paths[@]}"}
  git -C "$repo" rm --cached --quiet --ignore-unmatch -- \
    ${readable_paths[@]+"${readable_paths[@]}"}
  if $scoped; then
    _stage_scoped_manifest "$repo" "$notes_dir/.manifest" "$renamed" "$workspace"
  else
    git -C "$repo" add -- "$notes_dir/.manifest"
  fi

  echo ""
  echo "Manifest written: $abs_notes_dir/.manifest"
  echo "Obfuscated ${#obfuscated_paths[@]} file(s)."
)

# Restore all manifest entries unless specific IDs were requested. Only the
# CLI can opt into overwriting dirty readables; hooks always pass false.
deobfuscate_notes() {
  local abs_notes_dir="$1" force="$2"
  shift 2
  local stale_output="" output status=0 id relpath action quarantine_path
  local restored_ids=() removed=0 quarantined=0 found restored_id

  if [ "$#" -eq 0 ]; then
    stale_output=$(reconcile_stale_readable_notes "$abs_notes_dir") || {
      echo "Error: failed to reconcile stale readable notes" >&2
      return 1
    }
  fi

  output=$(NOTES_DEOBFUSCATE_FORCE="$force" rename_to_readable "$abs_notes_dir" "$@") || status=$?
  while IFS=$'\t' read -r id relpath; do
    [ -z "$id" ] && continue
    echo "  $id → $relpath"
    restored_ids+=("$id")
  done <<< "$output"

  while IFS=$'\t' read -r action relpath quarantine_path; do
    case "$action" in
      removed)
        echo "  removed stale readable: $relpath" >&2
        removed=$((removed + 1))
        ;;
      quarantined)
        echo "Warning: quarantined stale readable note: $relpath → $quarantine_path" >&2
        quarantined=$((quarantined + 1))
        ;;
    esac
  done <<< "$stale_output"

  for id in "$@"; do
    found=false
    for restored_id in ${restored_ids[@]+"${restored_ids[@]}"}; do
      if [ "$restored_id" = "$id" ]; then
        found=true
        break
      fi
    done
    if ! $found; then
      echo "Warning: unknown or already-deobfuscated ID '$id', skipped" >&2
    fi
  done

  # Even a partial restore must leave suppression and base hashes in sync
  # with the files that actually moved. Report the rename failure afterwards.
  local restored=${#restored_ids[@]} stale_total=$((removed + quarantined))
  if [ "$#" -eq 0 ]; then
    rebuild_status_suppression "$abs_notes_dir" \
      || echo "Warning: failed to rebuild status suppression" >&2
  elif [ "$restored" -gt 0 ]; then
    set_status_suppression "$abs_notes_dir" ${restored_ids[@]+"${restored_ids[@]}"} \
      || echo "Warning: failed to update status suppression" >&2
  fi
  if [ "$restored" -gt 0 ]; then
    _record_deobfuscation_base_hashes "$abs_notes_dir" ${restored_ids[@]+"${restored_ids[@]}"} \
      || echo "Warning: failed to record deobfuscation base hashes" >&2
  fi

  if [ "$status" -ne 0 ] && [ "$status" -ne 2 ]; then
    echo "Error: deobfuscation failed after restoring $restored file(s)" >&2
    return "$status"
  fi
  if [ "$status" -eq 2 ] && [ "$restored" -eq 0 ] && [ "$stale_total" -eq 0 ]; then
    echo "Nothing to deobfuscate."
    return 0
  fi

  echo ""
  echo "Restored $restored file(s). Manifest preserved for stable IDs."
  if [ "$stale_total" -gt 0 ]; then
    echo "Reconciled $stale_total stale readable file(s): $removed removed, $quarantined quarantined."
  fi
  echo ""
  echo "Use 'notes changes' to see edits. Use 'notes commit -m \"...\" <file>' or 'notes commit --all -m \"...\"' to commit note changes."
}
