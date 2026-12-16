#!/bin/bash
# Install Docker registry on a remote host via SSH.
# Called by reg-install.sh dispatcher; not intended for direct invocation.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/reg-common.sh"

aba_debug "Starting: $0 $* in $PWD"

reg_remote_pre_install "docker"

aba_progress "DONE|reg_config"
aba_progress "START|reg_env"

reg_pre_install_stale_check docker "$_ssh"

ask "Install Docker registry on remote host ($reg_ssh_user@$reg_host:$reg_root), accessible via $reg_hostport" || exit 1

aba_progress "DONE|reg_env"
aba_progress "START|reg_download"

aba_info "Installing Docker registry on remote host $reg_host ..."

# Ensure Docker image tarball exists
_docker_image="$(aba_installer_dir docker)/docker-reg-image-${ARCH}.tgz"
if [ ! -f "$_docker_image" ]; then
	aba_info "Downloading Docker registry image ..."
	make -s download-docker-image
fi

aba_info "Copying Docker registry image to remote host ..."
$_scp "$_docker_image" "$_target:$remote_dir/docker-reg-image-${ARCH}.tgz"

aba_progress "DONE|reg_download"
aba_progress "START|reg_install"

# --- Skip install if registry already running (idempotent resume) ---
if probe_host --any "$reg_url/v2/" "existing registry" 2>/dev/null; then
	aba_info "Registry already running at $reg_host:$reg_port — skipping install"
else
	# Mark state as "installing" so a retry can detect and recover from a partial install
	reg_mark_installing docker

	REGISTRY_DATA_DIR="$reg_root/data"
	REGISTRY_CERTS_DIR="$REGISTRY_DATA_DIR/.docker-certs"
	REGISTRY_AUTH_DIR="$REGISTRY_DATA_DIR/.docker-auth"

	# httpd-tools provides htpasswd. openssl signs the registry certificate.
	# A running registry skips this branch and does not rewrite the password
	# file. A failed dnf used to be ignored, and the remote shell then
	# truncated htpasswd before the command-not-found error.
	if ! $_ssh "command -v htpasswd >/dev/null 2>&1 && command -v openssl >/dev/null 2>&1"; then
		aba_info "Installing httpd-tools and openssl on $reg_host ..."
		$_ssh "$SUDO dnf install -y httpd-tools openssl" >> .remote_host_check.out 2>&1 || true
	fi
	if ! $_ssh "command -v htpasswd >/dev/null 2>&1"; then
		aba_abort "htpasswd is required on $reg_host to install the Docker registry." \
			"Install it with: sudo dnf install httpd-tools"
	fi
	if ! $_ssh "command -v openssl >/dev/null 2>&1"; then
		aba_abort "openssl is required on $reg_host to install the Docker registry." \
			"Install it with: sudo dnf install openssl"
	fi

	# Certs are written on the remote host before the container starts.
	reg_ensure_server_leaf docker "$_ssh"

	aba_info "Running Docker registry install on remote host ..."
	aba_info "  ssh $reg_ssh_user@$reg_host: podman run -d -p ${reg_port}:5000 --name registry-${reg_port} docker.io/library/registry:latest"
	if ! $_ssh "
		set -e
		podman load -i $remote_dir/docker-reg-image-${ARCH}.tgz
		mkdir -p '$REGISTRY_DATA_DIR' '$REGISTRY_CERTS_DIR' '$REGISTRY_AUTH_DIR'

		# Write beside the live file. A missing htpasswd truncates its target
		# before the command fails, and set -e then skips the mv.
		htpasswd -Bbn '$reg_user' '$reg_pw' > '$REGISTRY_AUTH_DIR/htpasswd.tmp'
		mv -f '$REGISTRY_AUTH_DIR/htpasswd.tmp' '$REGISTRY_AUTH_DIR/htpasswd'

		if podman ps --format '{{.Names}}' | grep -q '^registry-${reg_port}\$'; then
			echo '[ABA] Registry container registry-${reg_port} already running — skipping install' >&2
		else
			if podman ps -a --format '{{.Names}}' | grep -q '^registry-${reg_port}\$'; then
				echo '[ABA] Removing stale container registry-${reg_port} from a previous failed install ...' >&2
				podman rm -f registry-${reg_port}
			fi
			podman run -d \
				-p ${reg_port}:5000 \
				--restart=always --name registry-${reg_port} \
				-v '${REGISTRY_DATA_DIR}:/var/lib/registry:Z' \
				-v '${REGISTRY_CERTS_DIR}:/certs:Z' \
				-v '${REGISTRY_AUTH_DIR}:/auth:Z' \
				-e REGISTRY_HTTP_ADDR=0.0.0.0:5000 \
				-e REGISTRY_HTTP_TLS_CERTIFICATE=/certs/registry.crt \
				-e REGISTRY_HTTP_TLS_KEY=/certs/registry.key \
				-e REGISTRY_AUTH=htpasswd \
				-e 'REGISTRY_AUTH_HTPASSWD_REALM=Registry Realm' \
				-e REGISTRY_AUTH_HTPASSWD_PATH=/auth/htpasswd \
				docker.io/library/registry:latest

			# Ensure podman containers with --restart=always survive VM reboot
			if [ \"\$(id -u)\" -ne 0 ]; then
				if command -v loginctl >/dev/null; then
					if ! loginctl show-user \"\$USER\" -p Linger 2>/dev/null | grep -q 'Linger=yes'; then
						echo 'Enabling loginctl linger for rootless podman restart persistence ...'
						$SUDO loginctl enable-linger \"\$USER\"
					fi
				fi
				if ! systemctl --user is-enabled podman-restart.service >/dev/null 2>&1; then
					echo 'Enabling podman-restart service ...'
					systemctl --user enable podman-restart.service
				fi
			else
				if ! systemctl is-enabled podman-restart.service >/dev/null 2>&1; then
					echo 'Enabling podman-restart service ...'
					systemctl enable podman-restart.service
				fi
			fi
		fi
	"; then
		aba_abort "Docker registry install failed on remote host $reg_host." \
			"Check the output above for details."
	fi
fi

aba_progress "DONE|reg_install"
aba_progress "START|reg_firewall"
aba_progress "DONE|reg_firewall"
aba_progress "START|reg_postcfg"
aba_progress "DONE|reg_postcfg"
aba_progress "START|reg_verify"

REGISTRY_DATA_DIR="$reg_root/data"
REGISTRY_CERTS_DIR="$REGISTRY_DATA_DIR/.docker-certs"

reg_remote_post_install "docker" "$REGISTRY_CERTS_DIR/ca.crt"

reg_cleanup_backup
aba_progress "DONE|reg_verify"
