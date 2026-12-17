#!/bin/bash
# =============================================================================
# Pre-commit checks for aba repository
# =============================================================================
# Runs a series of sanity checks before a release commit is created.
# Called by build/release.sh (step 1) but can also be run standalone.
#
# What it does:
#   1. Stamps a build timestamp (ABA_BUILD) into scripts/aba.sh
#   2. Syncs RPM package lists from templates/ into the install script so
#      the install script always installs the right set of packages
#   3. Syntax-checks every .sh file in key directories
#   4. Verifies we're on the dev branch
#   5. Pulls latest changes from the remote
#
# Options:
#   --update-build     Stamp ABA_BUILD timestamp into scripts/aba.sh.
#                      Without this flag, the build stamp is NOT modified
#                      (safe for standalone validation runs).
#   --skip-version     Legacy alias: opposite sense -- skips stamp (no-op
#                      now that stamp is opt-in, kept for compatibility).
#   --release-branch   Skip the branch check (step 4) and git pull (step 5).
#                      Used by release.sh --ref when running on a temporary
#                      release branch that isn't dev and has no remote.
#
# Exit codes:
#   0 = All checks passed
#   1 = A check failed
# =============================================================================

set -e

# --- Terminal colours --------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# Navigate to repository root (one level up from build/)
cd "$(dirname "$0")/.." || exit 1
ABA_ROOT="$(pwd)"

echo -e "${YELLOW}=== Pre-Commit Checks ===${NC}\n"

# --- Parse options -----------------------------------------------------------
UPDATE_BUILD=false
RELEASE_BRANCH=false
for arg in "$@"; do
    case "$arg" in
        --update-build)   UPDATE_BUILD=true ;;
        --skip-version)   ;;  # Legacy no-op (stamp is now opt-in)
        --release-branch) RELEASE_BRANCH=true ;;
    esac
done

# =============================================================================
# Step 1: Update ABA_BUILD timestamp
# =============================================================================
# ABA_BUILD is a YYYYMMDDHHMMSS timestamp embedded in scripts/aba.sh.
# It lets users (and support) see exactly when the installed binary was built.
# Only updated with --update-build (called by release.sh or explicit commit flow).
if $UPDATE_BUILD; then
    echo -e "${YELLOW}[1/5] Updating ABA_BUILD timestamp...${NC}"
    new_build=$(date +%Y%m%d%H%M%S)
    sed -i "s/^ABA_BUILD=.*/ABA_BUILD=$new_build/g" scripts/aba.sh
    echo -e "${GREEN}      ✓ ABA_BUILD = $new_build${NC}\n"
else
    echo -e "${YELLOW}[1/5] Skipping BUILD timestamp (use --update-build to stamp)${NC}\n"
fi

# Guard: ABA_VERSION must be semver (e.g. 1.0.0, 2.1.3-rc1) -- catches merge corruption
_aba_ver=$(grep '^ABA_VERSION=' scripts/aba.sh | head -1 | cut -d= -f2)
if ! echo "$_aba_ver" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+'; then
    echo -e "${RED}      ✗ ABA_VERSION is not semver: '$_aba_ver'${NC}"
    echo -e "${RED}        This usually means a merge overwrote the version.${NC}"
    echo -e "${RED}        Fix: set ABA_VERSION=X.Y.Z in scripts/aba.sh${NC}\n"
    exit 1
fi

# =============================================================================
# Step 2a: Sync external RPM list
# =============================================================================
# templates/rpms-external.txt lists the RPM packages needed on an
# internet-connected host.  This step copies that list into the install
# script so the two stay in sync automatically.  The sed matches a specific
# line shape:  required_pkgs+=(...)  # Synced from templates/rpms-external.txt
echo -e "${YELLOW}[2a/6] Syncing external RPM list in install script...${NC}"
if [ -f templates/rpms-external.txt ]; then
    # The list file has a note after each name. install keeps names only.
    rpm_names=$(scripts/rpm-list.sh templates/rpms-external.txt) || exit 1
    rpm_list=$(printf '%s\n' "$rpm_names" | tr '\n' ' ' | sed 's/ *$//')
    sed -i "s|^required_pkgs+=([^)]*)  # Synced from templates/rpms-external.txt|required_pkgs+=($rpm_list)  # Synced from templates/rpms-external.txt|" install
    echo -e "${GREEN}       ✓ Synced external RPMs: $rpm_list${NC}\n"
else
    echo -e "${RED}       ✗ templates/rpms-external.txt not found${NC}\n"
    exit 1
fi

# =============================================================================
# Step 2b: Sync internal RPM list
# =============================================================================
# templates/rpms-internal.txt lists additional RPMs needed on an air-gapped
# (disconnected) host that receives a bundle.  Same sed technique as 2a but
# for the internal line.
echo -e "${YELLOW}[2b/6] Syncing internal RPM list for bundle installations...${NC}"
if [ -f templates/rpms-internal.txt ]; then
    rpm_internal_names=$(scripts/rpm-list.sh templates/rpms-internal.txt) || exit 1
    rpm_internal_list=$(printf '%s\n' "$rpm_internal_names" | tr '\n' ' ' | sed 's/ *$//')
    sed -i "s|^required_pkgs+=([^)]*)  # Synced from templates/rpms-internal.txt|required_pkgs+=($rpm_internal_list)  # Synced from templates/rpms-internal.txt|" install
    echo -e "${GREEN}       ✓ Synced internal RPMs: $rpm_internal_list${NC}\n"
else
    echo -e "${RED}       ✗ templates/rpms-internal.txt not found${NC}\n"
    exit 1
fi

# =============================================================================
# Step 3: Syntax-check all shell scripts
# =============================================================================
# Runs `bash -n` (parse-only, no execution) on every .sh file in the key
# source directories.  Catches typos, unmatched quotes, etc. before they
# reach users.
echo -e "${YELLOW}[3/6] Checking shell script syntax...${NC}"
failed=0
checked=0

for dir in scripts mirror templates bundles test/func tui/v2; do
    [ -d "$dir" ] || continue
    for script in "$dir"/*.sh; do
        [ -f "$script" ] || continue
        checked=$((checked + 1))
        if ! bash -n "$script" 2>/dev/null; then
            echo -e "${RED}      ✗ Syntax error: $script${NC}"
            bash -n "$script"  # Re-run without suppression to show the error
            failed=1
        fi
    done
done

if [ $failed -eq 1 ]; then
    echo -e "${RED}      ✗ Script syntax check FAILED${NC}\n"
    exit 1
fi

echo -e "${GREEN}      ✓ All $checked shell scripts have valid syntax${NC}\n"

# =============================================================================
# Step 4: Verify we're on the dev branch
# =============================================================================
# Skipped with --release-branch (used when release.sh --ref creates a
# temporary branch that isn't dev).
if $RELEASE_BRANCH; then
    echo -e "${YELLOW}[4/6] Skipping branch check (--release-branch)${NC}\n"
else
    echo -e "${YELLOW}[4/6] Verifying git branch...${NC}"
    current_branch=$(git branch --show-current)
    if [[ "$current_branch" != "dev" ]]; then
        echo -e "${RED}      ✗ Not on dev branch (current: $current_branch)${NC}\n"
        exit 1
    fi
    echo -e "${GREEN}      ✓ On dev branch${NC}\n"
fi

# =============================================================================
# Step 5: Pull latest changes
# =============================================================================
# Ensures we're building on top of the latest remote state.  Uses --rebase
# to keep commit history linear.
# Skipped with --release-branch (temp branch has no remote tracking branch).
if $RELEASE_BRANCH; then
    echo -e "${YELLOW}[5/6] Skipping git pull (--release-branch)${NC}\n"
else
    echo -e "${YELLOW}[5/6] Pulling latest changes...${NC}"
    if git pull --rebase 2>&1 | grep -q "Already up to date"; then
        echo -e "${GREEN}      ✓ Already up to date${NC}\n"
    else
        echo -e "${GREEN}      ✓ Pulled latest changes${NC}\n"
    fi
fi

# =============================================================================
# Step 6: Lint aba_warn / aba_abort usage
# =============================================================================
# Detects consecutive aba_warn or aba_abort calls that should be combined
# into a single call with follow-up lines as extra arguments.
# Correct:   aba_warn "Main message" "Follow-up line"
# Wrong:     aba_warn "Line 1"
#            aba_warn "Line 2"   <-- should be a follow-up arg, not a new call
#
# Exceptions: lines with -p flag (different prefix) or continuation lines (\)
# are not flagged.
echo -e "${YELLOW}[6/6] Checking aba_warn/aba_abort usage patterns...${NC}"
_lint_failed=0

for script in scripts/*.sh; do
    [ -f "$script" ] || continue
    prev_line=0
    prev_fn=""
    while IFS=: read -r linenum content; do
        # Strip leading whitespace from content
        content="${content#"${content%%[![:space:]]*}"}"
        # Get function name (aba_warn or aba_abort)
        fn="${content%% *}"
        # Skip lines with -p flag (different prefix = intentionally separate)
        if [[ "$content" == *" -p "* ]]; then
            prev_line=0; prev_fn=""; continue
        fi
        # Skip continuation lines (this line's content ends with \)
        if [[ "$content" == *'\' ]]; then
            prev_line=0; prev_fn=""; continue
        fi
        # Skip if this aba_abort/warn is a || continuation (previous source line ends with \)
        _prev_src=$(sed -n "$((linenum - 1))p" "$script")
        if [[ "$_prev_src" == *'\' ]]; then
            prev_line=0; prev_fn=""; continue
        fi
        # Check for consecutive same-function calls (within 2 source lines)
        # Skip if intervening lines contain control flow (separate branches, loops)
        if [ "$prev_fn" = "$fn" ] && [ $((linenum - prev_line)) -le 2 ]; then
            _between_has_flow=0
            if [ $((linenum - prev_line)) -eq 2 ]; then
                _mid=$((prev_line + 1))
                _mid_line=$(sed -n "${_mid}p" "$script")
                # Allow keyword alone at EOL (fi/else/done) — [^a-zA-Z_] alone misses that.
                if [[ "$_mid_line" =~ ^[[:space:]]*(done|fi|else|elif|esac|for|while|do|if|case)([^a-zA-Z_]|$) ]]; then
                    _between_has_flow=1
                fi
            fi
            if [ $_between_has_flow -eq 0 ]; then
                echo -e "  ${RED}$script:$linenum: consecutive '$fn' calls (combine with follow-up args)${NC}"
                _lint_failed=1
            fi
        fi
        prev_line=$linenum
        prev_fn="$fn"
    done < <(grep -n '^\s*aba_warn\b\|^\s*aba_abort\b' "$script" 2>/dev/null)
done

if [ $_lint_failed -eq 1 ]; then
    echo -e "${RED}      ✗ Found consecutive aba_warn/aba_abort calls that should be combined${NC}"
    echo -e "${RED}        Use: aba_warn \"Main message\" \"Follow-up line\" (multi-arg form)${NC}\n"
    exit 1
fi

echo -e "${GREEN}      ✓ aba_warn/aba_abort usage OK${NC}\n"

# =============================================================================
# Step 7: Verify README.md permalink anchors (only if README.md changed)
# =============================================================================
# README.md contains <a id="..."> permalink anchors referenced by external
# articles (Red Hat Developers blog, bundle README_FIRST.md, etc.).
# The HTML comment block at the top of README.md lists every inbound link
# as #anchor-name.  This step extracts those anchors and verifies each one
# still has a matching <a id="anchor-name"> in the file body.
# Only runs when README.md has staged or unstaged changes.
_readme_changed=""
git diff --name-only -- README.md 2>/dev/null | grep -q '^README.md$' && _readme_changed=1
git diff --cached --name-only -- README.md 2>/dev/null | grep -q '^README.md$' && _readme_changed=1

if [ "$_readme_changed" ]; then
    echo -e "${YELLOW}[7/7] Verifying README.md permalink anchors...${NC}"
    _anchor_missing=0
    while IFS= read -r _anchor; do
        [ -z "$_anchor" ] && continue
        if ! grep -q "<a id=\"$_anchor\">" README.md; then
            echo -e "  ${RED}✗ Missing permalink anchor: <a id=\"$_anchor\">${NC}"
            _anchor_missing=1
        fi
    done < <(sed -n '1,/^-->/p' README.md | grep -oE '#[a-z0-9][-a-z0-9]*' | sed 's/^#//' | sort -u)

    if [ $_anchor_missing -eq 1 ]; then
        echo -e "${RED}      ✗ README.md permalink anchors are broken!${NC}"
        echo -e "${RED}        External articles link to these anchors — do NOT remove them.${NC}"
        echo -e "${RED}        See the HTML comment block at the top of README.md for details.${NC}\n"
        exit 1
    fi
    echo -e "${GREEN}      ✓ All README.md permalink anchors verified${NC}\n"
else
    echo -e "${YELLOW}[7/7] Skipping README.md permalink check (file not changed)${NC}\n"
fi

# =============================================================================
# Step 8: Verify operator set entries exist in shipped catalogs
# =============================================================================
# Two-tier check against ALL shipped catalog index files:
#   - FAIL (exit 1) if an operator is not in ANY catalog version (typo/invalid)
#   - WARN if an operator exists in older catalogs but not the latest (deprecated)
_latest_catalog=""
for _cat_candidate in $(ls catalogs/redhat-operator-index-v4.* 2>/dev/null | sort -rV); do
    [ "$(wc -l < "$_cat_candidate")" -ge 100 ] && _latest_catalog="$_cat_candidate" && break
done
if [ -n "$_latest_catalog" ]; then
    _cat_ver=$(echo "$_latest_catalog" | grep -oE 'v[0-9]+\.[0-9]+')
    echo -e "${YELLOW}[8/8] Verifying operator set entries against all shipped catalogs...${NC}"

    # Build lookup from ALL catalog versions (union across every version)
    _all_versions_ops=$(mktemp)
    cat catalogs/redhat-operator-index-v* catalogs/certified-operator-index-v* catalogs/community-operator-index-v* 2>/dev/null \
        | awk '{print $1}' | sort -u > "$_all_versions_ops"

    # Build lookup from latest catalog only (for deprecation warnings)
    _latest_ops=$(mktemp)
    cat catalogs/redhat-operator-index-${_cat_ver} catalogs/certified-operator-index-${_cat_ver} catalogs/community-operator-index-${_cat_ver} 2>/dev/null \
        | awk '{print $1}' | sort -u > "$_latest_ops"

    _opset_invalid=0
    _opset_deprecated=0
    _opset_checked=0
    for _setfile in templates/operator-set-*; do
        [ -f "$_setfile" ] || continue
        _setname="${_setfile##*operator-set-}"
        while IFS= read -r _line; do
            [[ "$_line" =~ ^[[:space:]]*# ]] && continue
            [[ -z "$_line" ]] && continue
            _op="${_line%%#*}"
            _op="${_op#"${_op%%[![:space:]]*}"}"
            _op="${_op%"${_op##*[![:space:]]}"}"
            [[ -z "$_op" ]] && continue
            _opset_checked=$(( _opset_checked + 1 ))
            if ! grep -qx "$_op" "$_all_versions_ops"; then
                echo -e "  ${RED}✗ '$_op' (in set '$_setname') not found in ANY catalog${NC}"
                _opset_invalid=1
            elif ! grep -qx "$_op" "$_latest_ops"; then
                # Find which versions still have it
                _found_in=""
                for _cf in catalogs/redhat-operator-index-v* catalogs/certified-operator-index-v* catalogs/community-operator-index-v*; do
                    [ -f "$_cf" ] || continue
                    if awk '{print $1}' "$_cf" | grep -qx "$_op"; then
                        _v=$(echo "$_cf" | grep -oE 'v[0-9]+\.[0-9]+')
                        _found_in="${_found_in:+$_found_in, }$_v"
                    fi
                done
                echo -e "  ${YELLOW}⚠ '$_op' (in set '$_setname') not in ${_cat_ver} (found in: $_found_in)${NC}"
                _opset_deprecated=$(( _opset_deprecated + 1 ))
            fi
        done < "$_setfile"
    done
    rm -f "$_all_versions_ops" "$_latest_ops"

    if [ $_opset_invalid -eq 1 ]; then
        echo -e "${RED}      ✗ Operator set entries not found in ANY shipped catalog!${NC}"
        echo -e "${RED}        Fix typos or remove invalid entries before committing.${NC}\n"
        exit 1
    elif [ $_opset_deprecated -gt 0 ]; then
        echo -e "${YELLOW}      ⚠ $_opset_deprecated operator(s) only in older catalogs (see above)${NC}"
        echo -e "${GREEN}      ✓ All $_opset_checked operators exist in at least one catalog${NC}\n"
    else
        echo -e "${GREEN}      ✓ All $_opset_checked operators verified across all catalogs${NC}\n"
    fi
else
    echo -e "${YELLOW}[8/8] Skipping operator set check (no catalog index files found)${NC}\n"
fi

# =============================================================================
# [9/9] Check that scripts emit progress events for all planned step IDs
# =============================================================================
# progress-plan.sh declares PLAN step IDs for each workflow.
# The scripts that implement those workflows must emit START|<id> and DONE|<id>
# for every planned step.  Missing events cause the TUI to show "Stopped before
# all steps finished" even when the operation succeeded.
#
# Mapping: progress-plan.sh "install" declares reg_prep, rpms_ext, then
# reg_config..reg_verify.
# START|reg_prep is emitted with the PLANs. DONE|reg_prep is the dispatcher
# (reg-install.sh), once Make has extracted or downloaded the registry files.
# rpms_ext is the Makefile package prereq. Vendor scripts start at
# DONE|reg_config (the dispatcher emits START|reg_config) and own every
# later START/DONE pair.
echo -e "${YELLOW}[9/9] Checking progress events in registry install scripts...${NC}"
_progress_failed=0

# Extract only the install case's PLAN step IDs from progress-plan.sh
_plan_ids=()
while IFS= read -r line; do
    if [[ "$line" =~ aba_progress.*PLAN\|([a-z_0-9]+)\| ]]; then
        _plan_ids+=("${BASH_REMATCH[1]}")
    fi
done < <(awk '/^\tinstall\)$/{found=1; next} found && /^\t\t;;$/{exit} found' scripts/progress-plan.sh)

if [ ${#_plan_ids[@]} -eq 0 ]; then
    echo -e "${YELLOW}      ⚠ No PLAN IDs found in progress-plan.sh install case — skipping${NC}\n"
else
    # Dispatcher-owned steps are not repeated in each vendor script.
    if ! grep -q 'aba_progress "DONE|reg_prep"' scripts/reg-install.sh; then
        echo -e "${RED}      ✗ scripts/reg-install.sh: missing DONE|reg_prep${NC}"
        _progress_failed=1
    fi

    # Check every reg-install-*.sh script (excluding the dispatcher reg-install.sh)
    for script in scripts/reg-install-*.sh; do
        [ -f "$script" ] || continue
        [[ "$(basename "$script")" == "reg-install.sh" ]] && continue

        _script_events=$(grep -o 'aba_progress "[A-Z]*|[a-z_0-9]*"' "$script" 2>/dev/null || true)
        # Local installers close reg_config inside reg_install_begin, not in this file.
        if grep -q 'reg_install_begin' "$script"; then
            _script_events="${_script_events}"$'\n''aba_progress "DONE|reg_config"'
        fi
        _missing=()
        for id in "${_plan_ids[@]}"; do
            # rpms_ext: Makefile prereq. reg_prep: closed by the dispatcher.
            [[ "$id" == "rpms_ext" || "$id" == "reg_prep" ]] && continue
            # reg_config START is emitted by the dispatcher (reg-install.sh).
            # Remote vendor scripts emit DONE|reg_config themselves. Local ones
            # emit it from reg_install_begin.
            _has_done=$(echo "$_script_events" | grep -c "DONE|${id}" || true)
            if [ "$_has_done" -eq 0 ]; then
                _missing+=("$id")
            fi
        done
        if [ ${#_missing[@]} -gt 0 ]; then
            echo -e "${RED}      ✗ $script: missing DONE for step IDs: ${_missing[*]}${NC}"
            _progress_failed=1
        fi
    done

    # Upgrade: each reg-upgrade-*.sh vendor script owns every planned step.
    _upgrade_ids=()
    while IFS= read -r line; do
        if [[ "$line" =~ aba_progress.*PLAN\|([a-z_0-9]+)\| ]]; then
            _upgrade_ids+=("${BASH_REMATCH[1]}")
        fi
    done < <(awk '/^\tupgrade\)$/{found=1; next} found && /^\t\t;;$/{exit} found' scripts/progress-plan.sh)

    if [ ${#_upgrade_ids[@]} -eq 0 ]; then
        echo -e "${RED}      ✗ No PLAN IDs found in progress-plan.sh upgrade case${NC}"
        _progress_failed=1
    fi
    for script in scripts/reg-upgrade-*.sh; do
        [ -f "$script" ] || continue
        # reg-upgrade.sh only picks the vendor script. That script emits the steps.
        [ "$(basename "$script")" = reg-upgrade.sh ] && continue
        _missing=()
        for id in "${_upgrade_ids[@]}"; do
            grep -q "aba_progress \"START|${id}\"" "$script" || _missing+=("START|$id")
            grep -q "aba_progress \"DONE|${id}\"" "$script" || _missing+=("DONE|$id")
        done
        if [ ${#_missing[@]} -gt 0 ]; then
            echo -e "${RED}      ✗ $script: missing events: ${_missing[*]}${NC}"
            _progress_failed=1
        fi
    done

    if [ $_progress_failed -eq 1 ]; then
        echo -e "${RED}      ✗ Progress event check FAILED${NC}"
        echo -e "${RED}        Scripts must emit aba_progress START|<id> and DONE|<id> for every${NC}"
        echo -e "${RED}        step declared in progress-plan.sh. See reg-install-docker.sh as reference.${NC}\n"
        exit 1
    fi
    echo -e "${GREEN}      ✓ All registry install and upgrade scripts emit progress events for all planned steps${NC}\n"
fi

echo -e "${GREEN}=== All Pre-Commit Checks Passed! ===${NC}"
