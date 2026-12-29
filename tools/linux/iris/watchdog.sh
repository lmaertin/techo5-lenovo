#!/bin/sh
# Watchdog for echod on Iris: restarts echod if it dies or audio hangs.
# Started by S99techo5 and runs in the background.

ECHOD=/rom/echod
PIDFILE=/var/run/echod.pid
CHECK_INTERVAL=10
HUNG_THRESHOLD=120  # seconds without new log output = hung

LOGFILE=/tmp/echod.log
LAST_SIZE=0
HUNG_SINCE=0

log() {
    echo "watchdog: $1"
}

amp_reinit() {
    # Re-initialize the AD82128 amp in case registers are corrupt after a crash.
    # Page 0, Book 0
    i2cset -f -y 0 0x2d 0x00 0x00 2>/dev/null
    i2cset -f -y 0 0x2d 0x7f 0x00 2>/dev/null
    # HiZ transition
    i2cset -f -y 0 0x2d 0x03 0x02 2>/dev/null
    sleep 0.1
    # Stock init registers
    i2cset -f -y 0 0x2d 0x02 0x45 2>/dev/null
    i2cset -f -y 0 0x2d 0x14 0x11 2>/dev/null
    i2cset -f -y 0 0x2d 0x37 0x09 2>/dev/null
    i2cset -f -y 0 0x2d 0x39 0x26 2>/dev/null
    i2cset -f -y 0 0x2d 0x60 0x01 2>/dev/null
    i2cset -f -y 0 0x2d 0x61 0x0b 2>/dev/null
    i2cset -f -y 0 0x2d 0x66 0x87 2>/dev/null
    # Unmute
    i2cset -f -y 0 0x2d 0x06 0x00 2>/dev/null
    # Enter Play
    i2cset -f -y 0 0x2d 0x03 0x03 2>/dev/null
    sleep 0.5
}

restart_echod() {
    log "restarting echod..."
    # Kill echod and all child processes
    if [ -f $PIDFILE ]; then
        kill $(cat $PIDFILE) 2>/dev/null
    fi
    for pid in $(ps | grep "echod run" | grep -v grep | awk '{print $1}'); do
        kill $pid 2>/dev/null
    done
    sleep 2
    # Force kill if still alive
    for pid in $(ps | grep "echod run" | grep -v grep | awk '{print $1}'); do
        kill -9 $pid 2>/dev/null
    done
    sleep 1

    # Re-init amp before echod starts
    amp_reinit

    # Start echod fresh
    start-stop-daemon -S -b -m -p $PIDFILE -a $ECHOD -- run
    log "echod restarted (pid $(cat $PIDFILE 2>/dev/null))"

    # Reset hung detection
    HUNG_SINCE=0
    LAST_SIZE=0
}

# Give echod time to start up
sleep 30

while true; do
    sleep $CHECK_INTERVAL

    # Check 1: is echod alive?
    if ! ps | grep -q "[e]chod run"; then
        log "echod is dead"
        restart_echod
        sleep 30
        continue
    fi

    # Check 2: is echod hung? (log not growing)
    if [ -f "$LOGFILE" ]; then
        CUR_SIZE=$(wc -c < "$LOGFILE" 2>/dev/null || echo 0)
        NOW=$(date +%s)
        if [ "$CUR_SIZE" = "$LAST_SIZE" ]; then
            if [ "$HUNG_SINCE" = "0" ]; then
                HUNG_SINCE=$NOW
            elif [ $((NOW - HUNG_SINCE)) -ge $HUNG_THRESHOLD ]; then
                log "echod appears hung (no log output for ${HUNG_THRESHOLD}s)"
                restart_echod
                sleep 30
                continue
            fi
        else
            HUNG_SINCE=0
            LAST_SIZE=$CUR_SIZE
        fi
    fi

    # Check 3: is ALSA device stuck? (fuser shows echod holding it but no output)
    # This is a lighter check - if we detect ALSA errors in the log tail, restart
    if [ -f "$LOGFILE" ]; then
        if tail -5 "$LOGFILE" 2>/dev/null | grep -q "underrun\|audio open error\|amp did not reach Play"; then
            log "ALSA error detected in log"
            restart_echod
            sleep 30
            continue
        fi
    fi
done
