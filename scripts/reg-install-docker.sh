#!/bin/bash
# Install Docker/OCI registry on localhost.
# Called by reg-install.sh dispatcher; not intended for direct invocation.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/reg-common.sh"

aba_debug "Starting: $0 $* in $PWD"

reg_install_begin docker

REGISTRY_NAME="registry-${reg_port}"
REGISTRY_DATA_DIR="$reg_root/data"
REGISTRY_CERTS_DIR="$REGISTRY_DATA_DIR/.docker-certs"
REGISTRY_AUTH_DIR="$REGISTRY_DATA_DIR/.docker-auth"

ask "Install Docker registry on localhost ($(hostname -s)), accessible via $reg_hostport" || exit 1

aba_progress "DONE|reg_env"
aba_progress "START|reg_download"

aba_info "Installing Docker registry on localhost ..."

# Pre-load Docker registry image from tarball (for air-gapped environments)
_docker_image="$(aba_installer_dir docker)/docker-reg-image-${ARCH}.tgz"
if [ -f "$_docker_image" ]; then
	aba_info "Loading Docker registry image from $_docker_image ..."
	podman load -i "$_docker_image"
fi

aba_progress "DONE|reg_download"
aba_progress "START|reg_install"

# Mark state as "installing" so a retry can detect and recover from a partial install
reg_mark_installing docker

mkdir -p "$REGISTRY_DATA_DIR" "$REGISTRY_CERTS_DIR" "$REGISTRY_AUTH_DIR"

# CA and leaf live in the data directory. A copied tree keeps its CA and gets
# a leaf for this host. A leaf that already names this host is left alone.
reg_ensure_server_leaf docker

# --- Create htpasswd authentication ---
# Check before the redirect. A missing htpasswd truncates the file and the
# registry still starts.
ensure_htpasswd "to install the Docker registry"
aba_info "Creating authentication file ..."
if ! htpasswd -Bbn "$reg_user" "$reg_pw" > "$REGISTRY_AUTH_DIR/htpasswd.tmp"; then
	rm -f "$REGISTRY_AUTH_DIR/htpasswd.tmp"
	aba_abort "Could not write the registry password file."
fi
mv -f "$REGISTRY_AUTH_DIR/htpasswd.tmp" "$REGISTRY_AUTH_DIR/htpasswd"

# --- Skip container creation if already running (idempotent resume) ---
if podman ps --format '{{.Names}}' | grep -q "^${REGISTRY_NAME}$"; then
	aba_info "Registry container $REGISTRY_NAME already running — skipping install"
else
	if podman ps -a --format '{{.Names}}' | grep -q "^${REGISTRY_NAME}$"; then
		aba_info "Removing stale container '$REGISTRY_NAME' from a previous failed install ..."
		podman rm -f "$REGISTRY_NAME"
	fi

	# --- Start the registry container ---
	# Use --network host to avoid rootless podman pasta hairpin NAT bug:
	# with -p port mapping, connections from the host to its own FQDN/external IP
	# go through pasta's userspace proxy, which breaks the TLS handshake.
	aba_info "Starting Docker registry at $reg_url (data: $REGISTRY_DATA_DIR) ..."
	podman run -d \
		--network host \
		--restart=always \
		--name "$REGISTRY_NAME" \
		-v "${REGISTRY_DATA_DIR}:/var/lib/registry:Z" \
		-v "${REGISTRY_CERTS_DIR}:/certs:Z" \
		-v "${REGISTRY_AUTH_DIR}:/auth:Z" \
		-e REGISTRY_HTTP_ADDR=0.0.0.0:${reg_port} \
		-e REGISTRY_HTTP_DEBUG_ADDR=localhost:$(( reg_port + 10000 )) \
		-e REGISTRY_HTTP_TLS_CERTIFICATE=/certs/registry.crt \
		-e REGISTRY_HTTP_TLS_KEY=/certs/registry.key \
		-e REGISTRY_AUTH=htpasswd \
		-e "REGISTRY_AUTH_HTPASSWD_REALM=Registry Realm" \
		-e REGISTRY_AUTH_HTPASSWD_PATH=/auth/htpasswd \
		docker.io/library/registry:latest

	# Ensure podman containers with --restart=always survive VM reboot
	if [ "$(id -u)" -ne 0 ]; then
		# Rootless: keep user session alive after logout
		if command -v loginctl >/dev/null 2>&1; then
			if ! loginctl show-user "$USER" -p Linger 2>/dev/null | grep -q "Linger=yes"; then
				aba_info "Enabling loginctl linger for $USER (so registry survives reboot) ..."
				aba_sudo loginctl enable-linger "$USER"
			fi
		fi
		# Rootless: enable the user-level restart service
		if ! systemctl --user is-enabled podman-restart.service >/dev/null 2>&1; then
			aba_info "Enabling podman-restart service for $USER ..."
			systemctl --user enable podman-restart.service
		fi
	else
		# Root: enable the system-level restart service
		if ! systemctl is-enabled podman-restart.service >/dev/null 2>&1; then
			aba_info "Enabling podman-restart service ..."
			systemctl enable podman-restart.service
		fi
	fi
fi

aba_progress "DONE|reg_install"
aba_progress "START|reg_firewall"

reg_open_firewall

aba_progress "DONE|reg_firewall"
aba_progress "START|reg_postcfg"

# Save credentials and state BEFORE the connectivity check, so the user
# can recover with 'aba verify' or 'aba uninstall' if networking fails.
reg_post_install "$REGISTRY_CERTS_DIR/ca.crt" docker

aba_progress "DONE|reg_postcfg"
aba_progress "START|reg_verify"

# Phase 1: Wait for TLS listener (no auth = no lockout risk)
if ! try_cmd -n 10 -d 1 -m "Wait for registry on ${reg_host}:${reg_port}" -- \
	probe_host --any --quick "$reg_url/v2/" "registry readiness"; then
	_local_ips=$(hostname -I 2>/dev/null | xargs)
	_localhost_ok="no"
	probe_host --any --quick "https://localhost:$reg_port/v2/" "localhost" && _localhost_ok="yes"
	_ip_is_local="no"
	echo "$_local_ips" | grep -qw "${fqdn_ip:-}" 2>/dev/null && _ip_is_local="yes"

	aba_abort \
		"Registry installed but not reachable via FQDN." \
		"" \
		"  FQDN:         $reg_host → ${fqdn_ip:-unresolved}" \
		"  Localhost:     localhost:$reg_port responds: $_localhost_ok" \
		"  Local IPs:    $_local_ips" \
		"  IP is local:  $_ip_is_local" \
		"" \
		"Common causes:" \
		"  - DNS points to a different host (update DNS or set 'reg_ssh_key' in mirror.conf for remote install)" \
		"  - Firewall hairpin (sudo nft flush chain ip raw PREROUTING && sudo nft flush chain ip raw OUTPUT)" \
		"  - Firewall blocking port $reg_port (sudo iptables -P FORWARD ACCEPT && sudo iptables -F FORWARD)" \
		"" \
		"Credentials saved. After fixing: $(aba_cmd verify)"
fi

# Phase 2: Single auth check — NO retry to avoid brute-force lockout
if ! reg_check_v2_auth "$reg_url" "$reg_user" "$reg_pw"; then
	aba_abort \
		"Registry is reachable but authentication failed on $reg_host:$reg_port." \
		"Check registry credentials (reg_user=$reg_user in mirror.conf)." \
		"Credentials saved. After fixing: $(aba_cmd verify)"
fi

reg_cleanup_backup
aba_progress "DONE|reg_verify"
