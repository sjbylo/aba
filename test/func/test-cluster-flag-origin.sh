#!/bin/bash
# An exported cluster.conf value must not be passed as a make flag.
# A value on this make command line still is.

cd "$(dirname "$0")/../.." || exit 1

failed=0

# Print the value of key= on the script line. A missing key fails.
arg_of() {
	local line="$1" key="$2" hit
	hit=$(printf '%s\n' "$line" | tr ' ' '\n' | sed -n "s/^${key}=//p")
	if ! printf '%s\n' "$line" | tr ' ' '\n' | grep -q "^${key}="; then
		echo "MISSING $key in: $line" >&2
		return 1
	fi
	printf '%s\n' "$hit"
}

expect_arg() {
	local name="$1" line="$2" key="$3" want="$4" got
	if ! got=$(arg_of "$line" "$key"); then
		echo "FAIL: $name"
		failed=1
		return
	fi
	if [ "$got" = "$want" ]; then
		echo "PASS: $name"
	else
		echo "FAIL: $name"
		echo "  want: [$want]"
		echo "  got:  [$got]"
		failed=1
	fi
}

echo "=== cluster recipe drops inherited exports ==="
line=$(env api_vip=10.9.9.9 starting_ip=10.8.8.8 num_masters=3 \
	make -n cluster name=b96probe type=sno 2>/dev/null | grep '/setup-cluster.sh ' | head -1)
expect_arg "exported api_vip is empty" "$line" api_vip ""
expect_arg "exported starting_ip is empty" "$line" starting_ip ""
expect_arg "exported num_masters is empty" "$line" num_masters ""
expect_arg "command name is kept" "$line" name "b96probe"
expect_arg "command type is kept" "$line" type "sno"

echo "=== cluster recipe keeps a command-line value ==="
line=$(env api_vip=10.9.9.9 starting_ip=10.8.8.8 \
	make -n cluster name=b96probe type=sno api_vip=10.1.1.1 2>/dev/null | grep '/setup-cluster.sh ' | head -1)
expect_arg "command-line api_vip wins" "$line" api_vip "10.1.1.1"
expect_arg "other export stays empty" "$line" starting_ip ""

echo "=== cluster.conf recipe ==="
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/repo/templates" "$tmp/repo/cluster"
cp templates/cli-arg.mk "$tmp/repo/templates/cli-arg.mk"
cp templates/Makefile.cluster "$tmp/repo/cluster/Makefile"
touch "$tmp/repo/cluster/.init" "$tmp/repo/cluster/mirror.conf"

line=$(env api_vip=10.9.9.9 mac_prefix=00:50:56:0a: hostPrefix=23 \
	make -C "$tmp/repo/cluster" -n cluster.conf name=b96probe type=sno 2>/dev/null \
	| grep '/create-cluster-conf.sh ' | head -1)
expect_arg "cluster.conf drops exported api_vip" "$line" api_vip ""
expect_arg "cluster.conf drops exported mac_prefix" "$line" mac_prefix ""
expect_arg "cluster.conf drops exported hostPrefix" "$line" hostPrefix ""
expect_arg "cluster.conf keeps the name" "$line" name "b96probe"

line=$(env api_vip=10.9.9.9 \
	make -C "$tmp/repo/cluster" -n cluster.conf name=b96probe api_vip=10.2.2.2 mac_prefix=00:50:56:0b: 2>/dev/null \
	| grep '/create-cluster-conf.sh ' | head -1)
expect_arg "cluster.conf keeps command-line api_vip" "$line" api_vip "10.2.2.2"
expect_arg "cluster.conf keeps command-line mac_prefix" "$line" mac_prefix "00:50:56:0b:"

echo
if [ "$failed" -eq 0 ]; then
	echo "ALL TESTS PASSED"
	exit 0
fi
echo "SOME TESTS FAILED"
exit 1
