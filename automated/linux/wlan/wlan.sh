#!/bin/sh

# shellcheck disable=SC1091
. ../../lib/sh-test-lib
OUTPUT="$(pwd)/output"
RESULT_FILE="${OUTPUT}/result.txt"
export RESULT_FILE

TESTS="
    wlan-config-country
    wlan-1-nm
    wlan-2-nm-a
    wlan-sleep
    wlan-2-nm-b
    wlan-2-nm-disconnect
"
WLAN_INTERFACE="wlan0"
WLAN_SSID=""
WLAN_PASSWORD=""
WLAN_SLEEP=10
SKIP_REBOOT="false"
WLAN_AVAILABLE_TIMEOUT=10
SSID_VISIBLE_TIMEOUT=20

usage() {
    echo "Usage: $0 [-t tests] [-I wlan_interface] [-S wlan_sleep] [-r skip_reboot] -W <wlan_ssid> -P <wlan_password>" 1>&2
    exit 1
}

while getopts "t:I:S:W:P:r:h" o; do
    case "$o" in
    t) TESTS="${OPTARG}" ;;
    I) WLAN_INTERFACE="${OPTARG}" ;;
    S) WLAN_SLEEP="${OPTARG}" ;;
    W) WLAN_SSID="${OPTARG}" ;;
    P) WLAN_PASSWORD="${OPTARG}" ;;
    r) SKIP_REBOOT="${OPTARG}" ;;
    h|*) usage ;;
    esac
done

# revpi-config always exits 0 and prints the result of "enable" instead:
# "0" on success, otherwise an error code.
REVPI_CONFIG_SUCCESS="0"

_revpi_config_enable() {
    local result=""

    result="$(revpi-config enable "$1" | tr -d '[:space:]')"
    [ "${result}" = "${REVPI_CONFIG_SUCCESS}" ]
}

wlan_enable_ext_antenna() {
    local test_case_id=wlan-enable-ext-antenna
    local output=""

    output="$(revpi-config enable external-antenna)"
    if [ "${output}" -ne 0 ]; then
        report_fail "$test_case_id"
    else
        report_pass "$test_case_id"
        [ "${SKIP_REBOOT}" = "true" ] || \
            [ "${SKIP_REBOOT}" = "True" ] || shutdown -r +1
    fi
}

_wait_until() {
    local timeout="$1"
    local waited=0
    shift

    until "$@"; do
        if [ "$waited" -ge "$timeout" ]; then
            warn_msg "Timeout after ${timeout} s waiting for: $*"
            return 1
        fi
        sleep 1
        waited=$((waited + 1))
    done
}

# NetworkManager reports the device as "unavailable" for a moment after the
# radio is unblocked, and refuses to scan until it settles into
# "disconnected". Poll instead of guessing a fixed delay.
# shellcheck disable=SC2329 # called through _wait_until
_wlan_available() {
    ! nmcli -t -f DEVICE,STATE device status \
        | grep -q "^${WLAN_INTERFACE}:unavailable"
}

# A rescan only starts the scan; its results show up in the list later,
# depending on the band and the channels to scan.
# shellcheck disable=SC2329 # called through _wait_until
_ssid_visible() {
    local ssid="$1"

    nmcli --escape no -t -f SSID device wifi list ifname "${WLAN_INTERFACE}" \
        | grep -qxF -e "$ssid"
}

wlan_config_country() {
    local test_case_id=wlan-config-country

    if ! echo "options cfg80211 ieee80211_regdom=DE" > /etc/modprobe.d/cfg80211.conf; then
        warn_msg "$test_case_id: Unable to write cfg80211 country config"
        report_fail "$test_case_id"
        return 1
    fi
    if ! iw reg set DE; then
        warn_msg "$test_case_id: Unable to set WLAN regulatory domain"
        report_fail "$test_case_id"
        return 1
    fi
    if ! _revpi_config_enable ieee80211; then
        warn_msg "$test_case_id: Unable to enable WLAN radio"
        report_fail "$test_case_id"
        return 1
    fi
    if ! _wait_until "$WLAN_AVAILABLE_TIMEOUT" _wlan_available; then
        warn_msg "$test_case_id: ${WLAN_INTERFACE} still unavailable after enabling the radio"
        report_fail "$test_case_id"
        return 1
    fi

    report_pass "$test_case_id"
}

wlan_1_nm() {
    local test_case_id=wlan-1-nm

    if ! nmcli -c no device wifi rescan ifname "${WLAN_INTERFACE}"; then
        warn_msg "$test_case_id: Unable to start WLAN rescan"
        report_fail "$test_case_id"
        return 1
    fi

    if ! _wait_until "$SSID_VISIBLE_TIMEOUT" _ssid_visible "$WLAN_SSID"; then
        warn_msg "$test_case_id: Unable to find $WLAN_SSID in list of SSIDs"
        report_fail "$test_case_id"
        return 1
    fi

    report_pass "$test_case_id"
}

wlan_2_nm_a() {
    local test_case_id=wlan-2-nm-a

    if ! _wait_until "$SSID_VISIBLE_TIMEOUT" _ssid_visible "$WLAN_SSID"; then
        warn_msg "$test_case_id: Unable to find $WLAN_SSID in list of SSIDs"
        report_fail "$test_case_id"
        return 1
    fi

    if ! nmcli device wifi connect "${WLAN_SSID}" password "${WLAN_PASSWORD}" name TEST; then
        warn_msg "$test_case_id: Unable to connect to SSID: ${WLAN_SSID}"
        report_fail "$test_case_id"
        return 1
    fi

    report_pass "$test_case_id"
}

wlan_2_nm_b() {
    local test_case_id=wlan-2-nm-b
    local output=""

    if ! output="$(nmcli -t connection show TEST)"; then
        warn_msg "$test_case_id: Cannot show connection 'TEST'"
        report_fail "$test_case_id"
        return 1
    fi

    if ! echo "${output}" | grep -q "802-11-wireless.ssid:${WLAN_SSID}"; then
        warn_msg "$test_case_id: 802-11-wireless.ssid is not '$WLAN_SSID'"
        report_fail "$test_case_id"
        return 1
    fi
    if ! echo "${output}" | grep -q "802-11-wireless.mode:infrastructure"; then
        warn_msg "$test_case_id: 802-11-wireless.mode is not 'infrastructure'"
        report_fail "$test_case_id"
        return 1
    fi

    report_pass "$test_case_id"
}

wlan_2_nm_disconnect() {
    local test_case_id=wlan-2-nm-disconnect

    if ! nmcli connection delete TEST; then
        warn_msg "$test_case_id: Unable to remove connection 'TEST'"
        report_fail "$test_case_id"
        return 1
    fi

    report_pass "$test_case_id"
}

run() {
    local test_case_id="$1"
    local output=""
    info_msg "Running ${test_case_id} test..."

    case "${test_case_id}" in
    "wlan-enable-ext-antenna") wlan_enable_ext_antenna ;;
    "wlan-config-country") wlan_config_country ;;
    "wlan-1-nm") wlan_1_nm ;;
    "wlan-2-nm-a") wlan_2_nm_a ;;
    "wlan-2-nm-b") wlan_2_nm_b ;;
    "wlan-2-nm-disconnect") wlan_2_nm_disconnect ;;
    "wlan-sleep")
        sleep "${WLAN_SLEEP}"
        report_pass "$test_case_id"
        ;;
    *)
        error_msg "Undefined test..."
        ;;
    esac
}

# Test run.
create_out_dir "${OUTPUT}"

if [ -z "$WLAN_SSID" ] || [ -z "$WLAN_PASSWORD" ]; then
  echo "Options -W and -P are mandatory." >&2
  usage
fi

for t in $TESTS; do
    run "$t"
done

exit 0
