#!/bin/bash
# Proof, before any product change, that a registry can be served on a second
# hostname with the same CA.
#
#   docker   a real registry container. The leaf is reissued from ca.key.
#   quay     a leaf reissued from quay-rootCA/rootCA.key, then served.
#   omr      mirror-registry install -ssl-cert/-ssl-key, uninstall keeping
#            the data, then install again for a second hostname.
#
# The OMR installer takes the host quay unit. When that unit is already
# present, the OMR half runs as the temporary user aba-ca-reuse and that
# user is removed afterwards. This needs sudo.
#
#   test/func/test-reg-ca-reuse.sh
#
# Not registered in run-all-tests.sh. A live OMR install does not belong in
# the default suite.

if [ -n "${ABA_CA_REUSE_ROOT:-}" ]; then
	ROOT=$ABA_CA_REUSE_ROOT
else
	cd "$(dirname "$0")/../.." || exit 1
	ROOT=$PWD
fi

pass=0
fail=0
_ok() { pass=$((pass + 1)); printf '  PASS  %s\n' "$*"; }
_fail() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$*"; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/aba-ca-reuse.XXXXXX")
DOCKER_NAME=aba-ca-reuse-docker
DOCKER_PORT=5521
QUAY_PORT=5523
OMR_PORT=5522
OMR_BIN=${ABA_CA_REUSE_OMR_BIN:-$ROOT/mirror/omr/mirror-registry}
case $(uname -m) in
	x86_64) _img_arch=amd64 ;;
	aarch64) _img_arch=arm64 ;;
	*) _img_arch=$(uname -m) ;;
esac
OMR_IMAGE=${ABA_CA_REUSE_OMR_IMAGE:-$ROOT/mirror/omr/omr-image-${_img_arch}.tgz}
OMR_STARTED=0
OMR_ISO_USER=""
QUAY_PID=""

# Drop the temporary user after an isolated OMR run. The data dir is under
# /tmp and is owned by that user, so it is removed before the account goes.
_omr_iso_cleanup() {
	local u="$OMR_ISO_USER" uid
	[ -n "$u" ] || return 0
	uid=$(id -u "$u" 2>/dev/null || true)
	if [ -n "$uid" ]; then
		sudo find /tmp -maxdepth 1 -user "$u" -name 'aba-ca-reuse.*' -exec rm -rf {} + >/dev/null 2>&1 || true
		sudo pkill -u "$u" >/dev/null 2>&1 || true
		sudo loginctl disable-linger "$u" >/dev/null 2>&1 || true
		sudo userdel -r "$u" >/dev/null 2>&1 || true
	fi
	OMR_ISO_USER=""
}

cleanup() {
	if [ -n "$QUAY_PID" ]; then
		kill "$QUAY_PID" >/dev/null 2>&1 || true
		wait "$QUAY_PID" 2>/dev/null || true
	fi
	podman rm -f "$DOCKER_NAME" >/dev/null 2>&1 || true
	if [ "$OMR_STARTED" = 1 ] && [ -x "$OMR_BIN" ]; then
		"$OMR_BIN" uninstall -auto-approve -purge -data-dir "$WORK/omr" >/dev/null 2>&1 || true
	fi
	rm -rf "$WORK"
	_omr_iso_cleanup
}
trap cleanup EXIT

_fp() {
	openssl x509 -in "$1" -noout -fingerprint -sha256 | sed 's/.*=//'
}

_ca_new() {
	local crt="$1" key="$2"
	openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 30 \
		-subj "/CN=ABA-RegistryCA" \
		-addext "basicConstraints=critical,CA:TRUE" \
		-keyout "$key" -out "$crt" >/dev/null 2>&1
}

# Sign a leaf for one hostname. The CA file is not rewritten.
_leaf_new() {
	local host="$1" crt="$2" key="$3" ca_crt="$4" ca_key="$5"
	local req
	req=$(mktemp)
	openssl req -new -newkey rsa:2048 -nodes -keyout "$key" \
		-subj "/CN=${host}" \
		-addext "subjectAltName=DNS:${host}" \
		-out "$req" >/dev/null 2>&1
	openssl x509 -req -in "$req" -CA "$ca_crt" -CAkey "$ca_key" \
		-CAcreateserial -out "$crt" -days 30 -sha256 \
		-copy_extensions copy >/dev/null 2>&1
	rm -f "$req"
}

# Exit 0 when the handshake trusts $ca and the name matches.
_tls_ok() {
	local host="$1" port="$2" ca="$3"
	curl -sS -o /dev/null --max-time 10 --cacert "$ca" \
		--resolve "${host}:${port}:127.0.0.1" \
		"https://${host}:${port}/" >/dev/null 2>&1
}

# Exit 0 when the CA is trusted and the certificate name does not match.
_tls_name_mismatch() {
	local host="$1" port="$2" ca="$3" err
	err=$(curl -sS -o /dev/null --max-time 10 --cacert "$ca" \
		--resolve "${host}:${port}:127.0.0.1" \
		"https://${host}:${port}/" 2>&1) && return 1
	printf '%s\n' "$err" | grep -q 'subject name matches'
}

_port_busy() {
	ss -tln | grep -q ":${1} "
}

_wait_tls() {
	local host="$1" port="$2" ca="$3" n=1
	while [ "$n" -le 15 ]; do
		if _tls_ok "$host" "$port" "$ca"; then
			return 0
		fi
		sleep 1
		n=$((n + 1))
	done
	return 1
}

if [ -z "${ABA_CA_REUSE_OMR_ONLY:-}" ]; then
echo "=== docker: new leaf, same CA ==="

docker_dir=$WORK/docker
mkdir -p "$docker_dir"
host_a=ca-reuse-a.test
host_b=ca-reuse-b.test

if _port_busy "$DOCKER_PORT"; then
	_fail "docker port ${DOCKER_PORT} is already in use"
elif ! _ca_new "$docker_dir/ca.crt" "$docker_dir/ca.key"; then
	_fail "docker CA was not created"
elif ! _leaf_new "$host_a" "$docker_dir/registry.crt" "$docker_dir/registry.key" \
	"$docker_dir/ca.crt" "$docker_dir/ca.key"; then
	_fail "docker leaf for ${host_a} was not created"
elif ! podman run -d --name "$DOCKER_NAME" \
	--publish "127.0.0.1:${DOCKER_PORT}:5000" \
	--volume "${docker_dir}:/certs:Z" \
	--env REGISTRY_HTTP_ADDR=0.0.0.0:5000 \
	--env REGISTRY_HTTP_TLS_CERTIFICATE=/certs/registry.crt \
	--env REGISTRY_HTTP_TLS_KEY=/certs/registry.key \
	docker.io/library/registry:latest >/dev/null; then
	_fail "docker registry did not start"
else
	fp_before=$(_fp "$docker_dir/ca.crt")
	if _wait_tls "$host_a" "$DOCKER_PORT" "$docker_dir/ca.crt"; then
		_ok "docker serves ${host_a} under the original CA"
	else
		_fail "docker did not serve ${host_a}"
	fi
	if _tls_name_mismatch "$host_b" "$DOCKER_PORT" "$docker_dir/ca.crt"; then
		_ok "docker rejects ${host_b} before the leaf is reissued"
	else
		_fail "docker accepted ${host_b} before the leaf was reissued"
	fi

	podman stop "$DOCKER_NAME" >/dev/null
	if _leaf_new "$host_b" "$docker_dir/registry.crt" "$docker_dir/registry.key" \
		"$docker_dir/ca.crt" "$docker_dir/ca.key" \
		&& podman start "$DOCKER_NAME" >/dev/null \
		&& _wait_tls "$host_b" "$DOCKER_PORT" "$docker_dir/ca.crt"; then
		_ok "docker serves ${host_b} after the leaf is reissued"
	else
		_fail "docker did not serve ${host_b} after the leaf was reissued"
	fi
	fp_after=$(_fp "$docker_dir/ca.crt")
	if [ "$fp_before" = "$fp_after" ]; then
		_ok "docker CA fingerprint is unchanged"
	else
		_fail "docker CA fingerprint changed"
	fi
	if _tls_name_mismatch "$host_a" "$DOCKER_PORT" "$docker_dir/ca.crt"; then
		_ok "docker rejects the old hostname after the leaf is reissued"
	else
		_fail "docker still presents the old hostname"
	fi
	podman rm -f "$DOCKER_NAME" >/dev/null 2>&1 || true
fi

echo "=== quay: new leaf from quay-rootCA/rootCA.key, same CA ==="

quay_dir=$WORK/quay
mkdir -p "$quay_dir/quay-rootCA"
host_a=ca-reuse-a.test
host_b=ca-reuse-b.test

if _port_busy "$QUAY_PORT"; then
	_fail "quay port ${QUAY_PORT} is already in use"
elif ! _ca_new "$quay_dir/quay-rootCA/rootCA.pem" "$quay_dir/quay-rootCA/rootCA.key"; then
	_fail "quay CA was not created"
elif ! _leaf_new "$host_a" "$quay_dir/ssl.cert" "$quay_dir/ssl.key" \
	"$quay_dir/quay-rootCA/rootCA.pem" "$quay_dir/quay-rootCA/rootCA.key"; then
	_fail "quay leaf for ${host_a} was not created"
else
	fp_before=$(_fp "$quay_dir/quay-rootCA/rootCA.pem")
	if ! _leaf_new "$host_b" "$quay_dir/ssl.cert" "$quay_dir/ssl.key" \
		"$quay_dir/quay-rootCA/rootCA.pem" "$quay_dir/quay-rootCA/rootCA.key"; then
		_fail "quay leaf for ${host_b} was not created"
	else
		fp_after=$(_fp "$quay_dir/quay-rootCA/rootCA.pem")
		if [ "$fp_before" = "$fp_after" ]; then
			_ok "quay CA fingerprint is unchanged"
		else
			_fail "quay CA fingerprint changed"
		fi
		if openssl x509 -in "$quay_dir/ssl.cert" -noout -ext subjectAltName 2>/dev/null \
			| grep -q "DNS:${host_b}"; then
			_ok "quay leaf names ${host_b}"
		else
			_fail "quay leaf does not name ${host_b}"
		fi
		if openssl verify -CAfile "$quay_dir/quay-rootCA/rootCA.pem" \
			"$quay_dir/ssl.cert" >/dev/null 2>&1; then
			_ok "quay leaf verifies against the original CA"
		else
			_fail "quay leaf does not verify against the original CA"
		fi
		openssl s_server -accept "127.0.0.1:${QUAY_PORT}" \
			-cert "$quay_dir/ssl.cert" -key "$quay_dir/ssl.key" -www \
			>/dev/null 2>&1 &
		QUAY_PID=$!
		if _wait_tls "$host_b" "$QUAY_PORT" "$quay_dir/quay-rootCA/rootCA.pem"; then
			_ok "quay leaf for ${host_b} is served under the original CA"
		else
			_fail "quay leaf for ${host_b} was not served"
		fi
		if _tls_name_mismatch "$host_a" "$QUAY_PORT" "$quay_dir/quay-rootCA/rootCA.pem"; then
			_ok "quay leaf rejects the old hostname"
		else
			_fail "quay leaf still presents the old hostname"
		fi
		kill "$QUAY_PID" >/dev/null 2>&1 || true
		wait "$QUAY_PID" 2>/dev/null || true
		QUAY_PID=""
	fi
fi
fi

echo "=== omr: install our leaf, then a second hostname, same CA ==="

omr_blocked=""
if [ ! -x "$OMR_BIN" ] || [ ! -f "$OMR_IMAGE" ]; then
	omr_blocked="mirror-registry or omr-image.tgz is missing"
fi
if [ -z "$omr_blocked" ]; then
	os_id=$(. /etc/os-release && printf '%s' "$ID")
	os_major=$(. /etc/os-release && printf '%s' "$VERSION_ID" | cut -d. -f1)
	case "${os_id}:${os_major}" in
	rhel:9|rhel:10) ;;
	*) omr_blocked="OMR 3 runs only on RHEL 9 or 10 (this host is ${os_id} ${os_major})" ;;
	esac
fi
if [ -z "$omr_blocked" ]; then
	if systemctl --user is-active --quiet quay.service 2>/dev/null \
		|| systemctl is-active --quiet quay.service 2>/dev/null \
		|| [ -e "$HOME/.config/containers/systemd/quay.container" ] \
		|| [ -e /etc/systemd/system/quay.service ]; then
		omr_blocked="a quay unit is already installed on this host"
	fi
fi
if [ -z "$omr_blocked" ] && _port_busy "$OMR_PORT"; then
	omr_blocked="port ${OMR_PORT} is already in use"
fi

# Run the OMR install as a temporary user when this account already has the
# quay unit. mirror-registry would otherwise stop that unit.
_omr_run_isolated() {
	local u=aba-ca-reuse home=/var/tmp/aba-ca-reuse
	local uid start end n=0 counts p f child

	if ! sudo -n true >/dev/null 2>&1; then
		_fail "omr proof not run: this account has a quay unit and sudo is required to isolate it"
		return
	fi
	OMR_ISO_USER=$u
	if ! id "$u" >/dev/null 2>&1; then
		sudo useradd --create-home --home-dir "$home" --shell /bin/bash "$u"
	fi
	if ! grep -q "^${u}:" /etc/subuid; then
		start=$(awk -F: 'BEGIN{m=100000} {e=$2+$3; if (e>m) m=e} END{print m}' /etc/subuid)
		end=$((start + 65535))
		sudo usermod --add-subuids "${start}-${end}" --add-subgids "${start}-${end}" "$u"
	fi
	sudo loginctl enable-linger "$u"
	uid=$(id -u "$u")
	# The runtime dir is mode 700, so the socket check has to run as root.
	# enable-linger does not start a manager that has already gone idle.
	sudo systemctl start "user@${uid}.service"
	while ! sudo test -S "/run/user/${uid}/bus" && [ "$n" -lt 20 ]; do
		sleep 1
		n=$((n + 1))
	done
	if ! sudo test -S "/run/user/${uid}/bus"; then
		_fail "omr isolation user has no systemd bus"
		return
	fi
	sudo install -o "$u" -g "$u" -m 755 "$OMR_BIN" "$home/mirror-registry"
	sudo install -o "$u" -g "$u" -m 644 "$OMR_IMAGE" "$home/omr-image.tgz"
	sudo install -o "$u" -g "$u" -m 755 "$ROOT/test/func/test-reg-ca-reuse.sh" "$home/test-reg-ca-reuse.sh"
	counts=$home/omr-counts
	sudo rm -f "$counts"
	# Uninstall disables linger and drops /run/user/<uid>. Restart the user
	# manager while the proof is still running so the second install can
	# call podman.
	sudo -u "$u" -H \
		env XDG_RUNTIME_DIR="/run/user/${uid}" \
			DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${uid}/bus" \
			ABA_CA_REUSE_OMR_ONLY=1 \
			ABA_CA_REUSE_ROOT="$ROOT" \
			ABA_CA_REUSE_OMR_BIN="$home/mirror-registry" \
			ABA_CA_REUSE_OMR_IMAGE="$home/omr-image.tgz" \
			ABA_CA_REUSE_COUNTS="$counts" \
		bash -c 'cd "$HOME" && exec bash ./test-reg-ca-reuse.sh' &
	child=$!
	while kill -0 "$child" 2>/dev/null; do
		if ! sudo test -S "/run/user/${uid}/bus"; then
			# uninstall runs loginctl disable-linger, which takes the bus down.
			sudo loginctl enable-linger "$u" >/dev/null 2>&1 || true
			sudo systemctl start "user@${uid}.service" >/dev/null 2>&1 || true
		fi
		sleep 1
	done
	wait "$child" || true
	if sudo test -f "$counts"; then
		read -r p f <<<"$(sudo cat "$counts")"
		pass=$((pass + p))
		fail=$((fail + f))
	else
		_fail "omr isolated proof produced no result"
	fi
}

_omr_proof() {
	omr_data=$WORK/omr
	mkdir -p "$omr_data"
	host_a=$(hostname -f)
	host_b=localhost
	pw=CaReuseProof1
	if ! _ca_new "$omr_data/rootCA.pem" "$omr_data/rootCA.key"; then
		_fail "omr CA was not created"
	elif ! _leaf_new "$host_a" "$omr_data/ssl.cert" "$omr_data/ssl.key" \
		"$omr_data/rootCA.pem" "$omr_data/rootCA.key"; then
		_fail "omr leaf for ${host_a} was not created"
	else
		cp "$omr_data/rootCA.pem" "$WORK/omr-ca.pem"
		cp "$omr_data/rootCA.key" "$WORK/omr-ca.key"
		fp_before=$(_fp "$WORK/omr-ca.pem")
		OMR_STARTED=1
		if ! printf '%s\n' "$pw" | "$OMR_BIN" install \
			-data-dir "$omr_data" \
			-hostname "$host_a" \
			-port "$OMR_PORT" \
			-image-archive "$OMR_IMAGE" \
			-init-user init \
			-init-password-stdin \
			-ssl-cert "$omr_data/ssl.cert" \
			-ssl-key "$omr_data/ssl.key" \
			>"$WORK/omr-a.log" 2>&1; then
			_fail "omr install for ${host_a} failed"
			tail -n 20 "$WORK/omr-a.log" >&2 || true
		elif ! _tls_ok "$host_a" "$OMR_PORT" "$WORK/omr-ca.pem"; then
			_fail "omr did not serve ${host_a} under our CA"
		else
			_ok "omr serves ${host_a} under our CA"
			fp_installed=$(_fp "$omr_data/rootCA.pem")
			if [ "$fp_before" = "$fp_installed" ]; then
				_ok "omr kept our CA on the first install"
			else
				_fail "omr replaced our CA on the first install"
			fi
		fi

		if ! "$OMR_BIN" uninstall -auto-approve -data-dir "$omr_data" \
			>"$WORK/omr-uninstall.log" 2>&1; then
			_fail "omr uninstall keeping data failed"
			tail -n 20 "$WORK/omr-uninstall.log" >&2 || true
		elif [ ! -f "$omr_data/quay.db" ]; then
			_fail "omr uninstall removed quay.db"
		else
			_ok "omr uninstall kept quay.db"
			if [ -n "${XDG_RUNTIME_DIR:-}" ]; then
				# The bus can still be there for a moment after disable-linger.
				sleep 2
				n=0
				while [ ! -S "${XDG_RUNTIME_DIR}/bus" ] && [ "$n" -lt 30 ]; do
					sleep 1
					n=$((n + 1))
				done
				if [ ! -S "${XDG_RUNTIME_DIR}/bus" ]; then
					_fail "omr user bus did not return after uninstall"
					"$OMR_BIN" uninstall -auto-approve -purge -data-dir "$omr_data" \
						>"$WORK/omr-purge.log" 2>&1 || true
					OMR_STARTED=0
					return
				fi
			fi
			cp "$WORK/omr-ca.pem" "$omr_data/rootCA.pem"
			cp "$WORK/omr-ca.key" "$omr_data/rootCA.key"
			if ! _leaf_new "$host_b" "$omr_data/ssl.cert" "$omr_data/ssl.key" \
				"$omr_data/rootCA.pem" "$omr_data/rootCA.key"; then
				_fail "omr leaf for ${host_b} was not created"
			elif ! printf '%s\n' "$pw" | "$OMR_BIN" install \
				-data-dir "$omr_data" \
				-hostname "$host_b" \
				-port "$OMR_PORT" \
				-image-archive "$OMR_IMAGE" \
				-init-user init \
				-init-password-stdin \
				-ssl-cert "$omr_data/ssl.cert" \
				-ssl-key "$omr_data/ssl.key" \
				>"$WORK/omr-b.log" 2>&1; then
				_fail "omr reinstall for ${host_b} failed"
				tail -n 20 "$WORK/omr-b.log" >&2 || true
			elif ! _tls_ok "$host_b" "$OMR_PORT" "$WORK/omr-ca.pem"; then
				_fail "omr did not serve ${host_b} under our CA"
			else
				_ok "omr serves ${host_b} under our CA"
				fp_after=$(_fp "$omr_data/rootCA.pem")
				if [ "$fp_before" = "$fp_after" ]; then
					_ok "omr CA fingerprint is unchanged after the hostname move"
				else
					_fail "omr CA fingerprint changed after the hostname move"
				fi
				if _tls_name_mismatch "$host_a" "$OMR_PORT" "$WORK/omr-ca.pem"; then
					_ok "omr rejects the old hostname after the leaf is reissued"
				else
					_fail "omr still presents the old hostname"
				fi
			fi
		fi
		"$OMR_BIN" uninstall -auto-approve -purge -data-dir "$omr_data" \
			>"$WORK/omr-purge.log" 2>&1 || true
		OMR_STARTED=0
	fi
}

if [ -n "$omr_blocked" ] && [ "$omr_blocked" = "a quay unit is already installed on this host" ] \
	&& [ -z "${ABA_CA_REUSE_OMR_ONLY:-}" ]; then
	_omr_run_isolated
elif [ -n "$omr_blocked" ]; then
	_fail "omr proof not run: ${omr_blocked}"
else
	_omr_proof
fi

if [ -n "${ABA_CA_REUSE_COUNTS:-}" ]; then
	printf '%s %s\n' "$pass" "$fail" > "$ABA_CA_REUSE_COUNTS"
else
	echo "=== ${pass} passed, ${fail} failed ==="
fi
exit "$fail"
