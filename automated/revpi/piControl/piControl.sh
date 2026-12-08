#!/bin/sh

# shellcheck disable=SC1091
. ../../lib/sh-test-lib
OUTPUT="$(pwd)/output"
RESULT_FILE="${OUTPUT}/result.txt"
export RESULT_FILE
TESTS="pc-1 pc-2 pc-perms pc-cycle-time-sample pc-set-cycle-time"
SKIP_INSTALL=false
PICONTROL_DEV="/dev/piControl0"
PICONTROL_SYSFS_PATH="/sys/class/piControl/piControl0"
PICONTROL_SYSFS_LAST_CYCLE_PATH="$PICONTROL_SYSFS_PATH"/last_cycle
PICONTROL_SYSFS_CYCLE_DURATION_PATH="$PICONTROL_SYSFS_PATH"/cycle_duration
EFFECTIVE_MIN_CYCLE_TIME=15000

usage() {
    echo "Usage: $0 [-e <min cycle time in us] [-s <true|false>] [-t TESTS]" 1>&2
    exit 1
}

while getopts "e:s:t:h" o; do
    case "$o" in
    e) EFFECTIVE_MIN_CYCLE_TIME="${OPTARG}" ;;
    s) SKIP_INSTALL="${OPTARG}" ;;
    t) TESTS="${OPTARG}" ;;
    h|*) usage ;;
    esac
done

check_dmesg() {
    local log_level="$1"
    local param_grep="$2"
    local dmesg_output=""

    dmesg_output="$(dmesg -l "$log_level" \
        | grep -E "$param_grep" \
        | grep -v "loading out-of-tree module taints kernel.")"

    # Check existance of HAT EEPROM according to document:
    # https://gitlab.com/revolutionpi/revpi-hat-eeprom/blob/master/docs/RevPi-HAT-EEPROM-Format.md#custom-atoms
    if [ ! -e /proc/device-tree/hat/custom_1 ]; then
        dmesg_output="$(echo "$dmesg_output" \
            | grep -v "No HAT eeprom detected: Fallback to default serial")"
    fi

    if [ -n "$dmesg_output" ]; then
        info_msg "Something went wrong..."
        info_msg "log_level: $log_level"
        info_msg "param_grep: $param_grep"
        echo "$dmesg_output"
        warn_msg "piControl error(s) occured. Check output of warning messages above."

        return "$(echo "$dmesg_output" | wc -l)"
    fi
}

pc_cycle_time_sample() {
    local last_cycle_time cycle_duration cycle_diff
    local test_result=fail

    if [ ! -r "$PICONTROL_SYSFS_LAST_CYCLE_PATH" ]; then
        warn_msg "File '$PICONTROL_SYSFS_LAST_CYCLE_PATH' cannot be read."
        report_fail pc-cycle-time-sample
        return 1
    fi

    if [ ! -r "$PICONTROL_SYSFS_CYCLE_DURATION_PATH" ]; then
        warn_msg "File '$PICONTROL_SYSFS_CYCLE_DURATION_PATH' cannot be read."
        report_fail pc-cycle-time-sample
        return 1
    fi

    last_cycle_time="$(cat "$PICONTROL_SYSFS_LAST_CYCLE_PATH")"
    cycle_duration="$(cat "$PICONTROL_SYSFS_CYCLE_DURATION_PATH")"

    # the cycle_duration can be set as low as 500 microseconds, which is "as
    # fast as possible". devices usually hover around 12000-15000 microseconds
    # depending on the setup, so make sure the lowest realistic value is taken
    # for the test
    if [ "$cycle_duration" -lt "$EFFECTIVE_MIN_CYCLE_TIME" ]; then
        info_msg "current cycle time of $cycle_duration is too low for setup, using $EFFECTIVE_MIN_CYCLE_TIME instead"
        cycle_duration="$EFFECTIVE_MIN_CYCLE_TIME"
    fi

    cycle_diff="$(printf "%d" \
        "$((last_cycle_time - cycle_duration))" | cut -d'-' -f2)"

    info_msg "cycle_duration: $cycle_duration, last_cycle_time: $last_cycle_time, cycle_diff: $cycle_diff"

    if [ "$cycle_diff" -lt 2000 ]; then
        test_result=pass
        report_pass pc-cycle-time-sample
    else
        test_result=fail
        report_fail pc-cycle-time-sample
    fi
    add_metric pc-cycle-time-sample-metric "$test_result" "$last_cycle_time" us
}

pc_set_cycle_time() {
    local initial_cycle_time cycle_time_steps=5000 cycle_time
    local last_cycle_time=0 last_cycle_diff=0
    local err=""

    if [ ! -r "$PICONTROL_SYSFS_LAST_CYCLE_PATH" ]; then
        warn_msg "File '$PICONTROL_SYSFS_LAST_CYCLE_PATH' cannot be read."
        report_fail pc-set-cycle-time
        return 1
    fi

    if [ ! -r "$PICONTROL_SYSFS_CYCLE_DURATION_PATH" ]; then
        warn_msg "File '$PICONTROL_SYSFS_CYCLE_DURATION_PATH' cannot be read."
        report_fail pc-set-cycle-time
        return 1
    fi

    initial_cycle_time="$(cat "$PICONTROL_SYSFS_CYCLE_DURATION_PATH")"
    trap 'printf "%d\n" "$initial_cycle_time" \
        > "$PICONTROL_SYSFS_CYCLE_DURATION_PATH"' EXIT HUP INT TERM
    cycle_time="$initial_cycle_time"
    if [ "$cycle_time" -lt "$EFFECTIVE_MIN_CYCLE_TIME" ]; then
        info_msg "current cycle time of $cycle_time is too low, starting with $EFFECTIVE_MIN_CYCLE_TIME instead"
        cycle_time="$EFFECTIVE_MIN_CYCLE_TIME"
    fi

    # max piControl cycle time is 45000
    while [ "$cycle_time" -le "45000" ] \
        && [ -z "$err" ] ; do
        printf 'test %d\n' "$cycle_time"
        printf "%d\n" "$cycle_time" \
            > "$PICONTROL_SYSFS_CYCLE_DURATION_PATH"
        # let picontrol settle
        sleep 0.5

        last_cycle_time="$(cat "$PICONTROL_SYSFS_LAST_CYCLE_PATH")"
        last_cycle_diff="$(printf "%d" \
            "$((last_cycle_time - cycle_time))" | cut -d'-' -f2)"

        if [ "$last_cycle_diff" -gt "2000" ]; then
            err="last cycle deviates by over 2000 (set: $cycle_time, measured: $last_cycle_time, diff: $last_cycle_diff)"
            warn_msg "$err"
            break
        fi

        cycle_time=$((cycle_time + cycle_time_steps))
    done

    # restore initial cycle time before the test ran
    printf "%d\n" "$initial_cycle_time" \
        > "$PICONTROL_SYSFS_CYCLE_DURATION_PATH"
    trap - EXIT HUP INT TERM

    [ -z "$err" ]
    check_return pc-set-cycle-time
}

run() {
    local test_case_id="$1"
    info_msg "Running ${test_case_id} test..."

    case "$test_case_id" in
    "pc-1")
        local errors
        local res

        info_msg "Output piControl in dmesg"
        dmesg | grep piControl

        check_dmesg "emerg,alert,crit,err,warn" "piControl"
        errors=$?
        if [ $errors -gt 0 ]; then
            res=fail
        else
            res=pass
        fi
        add_metric "$test_case_id-errors" "$res" "$errors" lines

        # Catch errors or failures from other levels
        check_dmesg "notice,info,debug" "piControl.*fail|piControl.*err|piControl.*incorrect"
        errors=$?
        if [ $errors -gt 0 ]; then
            res=fail
        else
            res=pass
        fi
        add_metric "$test_case_id-missed-errors" "$res" "$errors" lines
        ;;
    "pc-2")
        run_test_case "[ -e '$PICONTROL_DEV' ]" "$test_case_id"
        ;;
    "pc-perms")
        # permissions for /dev/piControl0 have only been introduced in
        # bookworm. skip this test for all versions before bookworm.
        . /etc/os-release
        if [ "$VERSION_ID" -lt 12 ]; then
            info_msg "Release is $VERSION (<12), skipping $test_case_id"
            report_skip "$test_case_id-picontrol-dev-permissions-660"
            report_skip "$test_case_id-picontrol-dev-group-picontrol"
            return
        fi

        run_test_case \
            "[ '$(stat -c "%a" "$PICONTROL_DEV")' = '660' ]" \
            "$test_case_id-picontrol-dev-permissions-660"

        run_test_case \
            "[ '$(stat -c "%G" "$PICONTROL_DEV")' = 'picontrol' ]" \
            "$test_case_id-picontrol-dev-group-picontrol"
        ;;
    pc-cycle-time-sample) pc_cycle_time_sample ;;
    pc-set-cycle-time) pc_set_cycle_time ;;
    *) error_msg "Invalid test case '$test_case_id'" ;;
    esac
}

# Test run.
create_out_dir "${OUTPUT}"

install_deps coreutils "$SKIP_INSTALL"

for t in $TESTS; do
    run "$t"
done

exit 0
