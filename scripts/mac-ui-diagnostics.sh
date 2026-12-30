#!/bin/bash
# Hosted Mac fixtures only. Keep evidence outside the runner XCTest replaces on timeout.
set -u
results=build/results
mkdir -p "$results"

capture() {
    local prefix="$results/issue205-$1" pid
    echo "Issue205 $1 at $(date -u)"
    ps -axo pid,ppid,state,%cpu,comm | grep -E '/(PRHub|PRHubMacUITests-Runner|WindowServer|testmanagerd|tccd)$' > "$prefix.ps"
    cat "$prefix.ps"
    /usr/sbin/screencapture -x "$prefix.png" &
    /usr/bin/log show --last 60s --style compact --predicate 'process == "PRHub"' > "$prefix.log" &
    # Runner setup can block before the app exists. Sample only this build's two executables.
    for pid in $(awk '/\/PRHub$|\/PRHubMacUITests-Runner$/ { print $1 }' "$prefix.ps"); do
        /usr/bin/sample "$pid" 2 5 -file "$prefix-$pid.sample" &
    done
    # A blocked WindowServer may prevent even screencapture from finishing.
    for ((second = 0; second < 40; second++)); do
        [[ -n $(jobs -pr) ]] || break
        sleep 1
    done
    for pid in $(jobs -pr); do kill "$pid" 2>/dev/null || true; done
    wait
    for trace in "$prefix"-*.sample; do
        if [[ -f "$trace" ]]; then
            echo "Issue205 trace $trace"
            sed -n '/^Call graph:/,/^Total number in stack/p' "$trace" | head -100
        fi
    done
    wc -c "$prefix.log" "$prefix.png" "$prefix"-*.sample
}

case_number=0
completed=0
active=0
reference=0
while :; do
    if IFS= read -r -t 18 line; then
        # Preserve diagnostic lines and all XCTest output, even on a verbose build.
        if [[ $case_number != 0 || $line == "Test Case "* || $line == *"error:"* || $line == *"warning:"* ]]; then
            printf '%s\n' "$line"
        fi
        case "$line" in
            "Test Case "*" started"*) ((case_number+=1)); active=1 ;;
            "Test Case "*passed*) ((completed+=1)); active=0 ;;
            "Test Case "*) active=0 ;;
            *"Click "*)
                if [[ $reference == 0 && $line == *"pr-review-changes"* ]]; then
                    reference=1
                    capture reference &
                fi ;;
        esac
    elif [[ $? -gt 128 ]]; then
        if [[ $active == 1 ]]; then
            capture "stall-$case_number" &
            active=0
        fi
    else
        break
    fi
done
wait
echo "Issue205 started=$case_number passed=$completed"
[[ $completed == "$case_number" && $completed -gt 0 ]]
