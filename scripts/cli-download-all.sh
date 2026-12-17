#!/bin/bash
# ── Contract ──────────────────────────────────────────────────────────
# Script:  cli-download-all.sh
# Purpose: Orchestrate parallel, non-blocking CLI tarball downloads.
#          run_once wraps Make from OUTSIDE (ADR-002 boundary rule).
#
# Modes (mutually exclusive):
#   (default)      Start background downloads for all tools (non-blocking).
#                  run_once handles backgrounding internally — no '&'.
#   --wait         Block until every download task has completed.
#                  run_once reloads command from saved cmd.sh — no command needed.
#   --reset        Reset download task state (forces re-download on next run).
#   --no-version   Only start downloads for version-independent tools
#                  (oc-mirror, butane, govc) — used when ocp_version is unknown.
#   --extra        Use out-download-extra-clis (virtctl, kn, tkn, helm, opm,
#                  argocd, roxctl). Combine with --wait/--reset as usual.
#                  Used by make-bundle.sh / reg-save.sh only — not everyday ABA.
#   --upgrade-to <ver>  Download oc + openshift-install for <ver> (parallel).
#                  Used by reg-save.sh to fetch CLIs for upgrade target version.
#
# Optional positional args after the mode flag are tool names to filter on.
#   e.g.  cli-download-all.sh --wait oc openshift-install
#   No tool args = all tools.
#
# Inputs:
#   cli/Makefile targets: out-download-all | out-download-no-version
#   Each target outputs "tool[:version] ..." (e.g. "oc:4.20.12 oc-mirror butane govc")
#
# Task IDs:
#   cli:download:<item> where <item> includes version suffix for versioned tools.
#   e.g. "cli:download:oc:4.20.12", "cli:download:govc", "cli:download:oc-mirror"
#   When ABA_CLI_ARCH is set, the id gains :$ABA_CLI_ARCH so a host download
#   is not reused for another architecture.
#   These match what ensure_*() functions wait on.
#
# Callers (9+): aba.sh, include_all.sh, Makefile (tar/tarrepo), cli/Makefile,
#   reg-save.sh, make-bundle.sh, tui/v2/abatui2.sh, cli-install-all.sh
# ──────────────────────────────────────────────────────────────────────

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
cd "$ABA_ROOT" || exit 1

aba_debug "Starting: $0 $* in $PWD"

# Parse mode flag (mutually exclusive)
mode=start
make_list_target=out-download-all
target_ocp_version=""

if [ "${1:-}" = "--wait" ]; then
	mode=wait
	shift
elif [ "${1:-}" = "--reset" ]; then
	mode=reset
	shift
fi

if [ "${1:-}" = "--no-version" ]; then
	make_list_target=out-download-no-version
	shift
fi

# Optional convenience CLIs (virtctl, kn, tkn, helm, opm, argocd, roxctl).
# Used by make-bundle / reg-save — NOT the everyday download-all list.
if [ "${1:-}" = "--extra" ]; then
	make_list_target=out-download-extra-clis
	shift
fi

if [ "${1:-}" = "--upgrade-to" ]; then
	target_ocp_version="$2"
	shift 2
fi

tool_filter=("$@")

aba_debug "Mode: $mode filter=[${tool_filter[*]}] list_target=$make_list_target target_ver=$target_ocp_version"

export PLAIN_OUTPUT=1
aba_debug "PLAIN_OUTPUT=1 (suppressing progress indicators)"

showed_wait_msg=false

# When --upgrade-to is given, override ocp_version for the make calls
if [ "$target_ocp_version" ]; then
	make_ocp_override="ocp_version=$target_ocp_version"
else
	make_ocp_override=""
fi

# Command-line, not just the environment: run_once replays the saved command.
make_arch_arg=
arch_task=
if [ -n "${ABA_CLI_ARCH:-}" ]; then
	make_arch_arg="ABA_CLI_ARCH=$ABA_CLI_ARCH"
	arch_task=":$ABA_CLI_ARCH"
fi

# Without internet, don't attempt CLI downloads.
# CLIs arrive via the aba-transfer.tar bundle or the original install bundle.
# Peek at the cached internet-check result (set by TUI startup or aba.sh early init).
# If a cached result exists and says "no internet", skip.  If no cached result exists,
# fall through — the download attempt will fail and run_once records the failure.
if run_once -p -i "aba:check:internet" 2>/dev/null && \
   ! { run_once -E -i "aba:check:internet" 2>/dev/null | grep -q '^0$'; }; then
	if [[ "$mode" == "wait" ]]; then
		aba_debug "No internet (cached): checking if CLIs are already installed"
	elif [[ "$mode" == "start" ]]; then
		aba_debug "No internet (cached): skipping CLI download initiation"
		exit 0
	fi
fi

# Versioned downloads need ocp_version — bail out early if it's unset
# Shell var may be empty even when aba.conf has the value (Makefile reads it directly)
if [[ -z "${ocp_version:-}" && -f aba.conf ]]; then
	ocp_version=$(fetch_value ocp_version aba.conf) || ocp_version=
fi
if [[ "$make_list_target" != "out-download-no-version" && -z "${target_ocp_version:-}" && -z "${ocp_version:-}" ]]; then
	aba_debug "ocp_version not set — skipping versioned CLI downloads"
	exit 0
fi

aba_debug "Fetching download list from cli/Makefile ($make_list_target)"
items=$(make --no-print-directory -sC cli "$make_list_target" $make_ocp_override) || {
	aba_abort "Failed to get download list from cli/Makefile ($make_list_target)"
}

for item in $items
do
	tool="${item%%:*}"  # strip version tag for filtering (e.g. "oc:4.20.12" -> "oc")

	# Sanity-check the tool name from Makefile output
	if [[ ! "$tool" =~ ^[a-z][-a-z]*$ ]]; then
		aba_error "Unexpected tool name from cli/Makefile: '$tool' (item='$item')"
		continue
	fi

	# If a filter was given, skip tools not in the list
	if [[ ${#tool_filter[@]} -gt 0 ]] && ! printf '%s\n' "${tool_filter[@]}" | grep -qx "$tool"; then
		aba_debug "Skipping $tool (not in filter)"
		continue
	fi

	# Task ID includes version suffix for versioned tools (e.g. cli:download:oc:4.20.12)
	task_id="cli:download:${item}${arch_task}"

	aba_debug "$mode: item=$item tool=$tool task_id=$task_id"

	if [[ "$mode" == "reset" ]]; then
		run_once -r -i "$task_id"
	elif [[ "$mode" == "wait" ]]; then
		# Already complete? Skip silently.
		if run_once -p -i "$task_id"; then
			aba_debug "CLI download already complete: $tool"
			continue
		fi
		if ! $showed_wait_msg; then
			aba_info "Waiting for background CLI downloads to finish ..."
			showed_wait_msg=true
		fi
		# Idempotent start (guarantees cmd.sh exists for the wait)
		# SOFT_EXTRA is set by cli_download_extra_clis for bundle/save (optional CLIs).
		run_once -i "$task_id" -- make -sC cli download-$tool $make_ocp_override $make_arch_arg ${SOFT_EXTRA:+SOFT_EXTRA=$SOFT_EXTRA}
		# Wait without command — run_once reloads from saved cmd.sh
		if ! run_once -q -w -i "$task_id"; then
			# Safety net: govc download failure is non-fatal for non-vmw platforms
			# (normally govc won't be in the tool list for non-vmw, but handle edge cases)
			if [[ "$tool" == "govc" && "${platform:-}" != "vmw" ]]; then
				aba_warn "govc failed to download — ignoring since platform != vmw."
			elif [[ "$make_list_target" == "out-download-extra-clis" ]]; then
				# Convenience CLIs only — never abort bundle/save for these
				aba_warn "Optional extra CLI download failed for $tool — continuing."
			else
				aba_error "Download failed for $tool"
				exit 1
			fi
		fi
	else
		# Skip download only if an install task for this tool is CURRENTLY
		# RUNNING — its Make handles the download via file prerequisites and
		# starting both would race on the same tarball (ADR-008 Finding 5).
		# A previously completed install (possibly for an older version) does
		# NOT block — there's no race with a finished process.
		inst_task=""
		case "$tool" in
			oc-mirror)          inst_task="$TASK_INST_OC_MIRROR" ;;
			oc)                 inst_task="$TASK_INST_OC" ;;
			openshift-install)  inst_task="$TASK_INST_OPENSHIFT_INSTALL" ;;
			govc)               inst_task="$TASK_INST_GOVC" ;;
			butane)             inst_task="$TASK_INST_BUTANE" ;;
			virtctl|kn|tkn|helm|opm|argocd|roxctl) inst_task="cli:install:$tool" ;;
		esac
		if [[ -n "$inst_task" ]] && run_once -A -i "$inst_task" 2>/dev/null && ! run_once -p -i "$inst_task" 2>/dev/null; then
			aba_debug "Skipping download for $tool — install task currently running"
			continue
		fi

		# Start mode: run_once backgrounds internally — no '&' needed
		run_once -i "$task_id" -- make -sC cli download-$tool $make_ocp_override $make_arch_arg ${SOFT_EXTRA:+SOFT_EXTRA=$SOFT_EXTRA}
	fi
done
aba_debug "All CLI download tasks processed"
