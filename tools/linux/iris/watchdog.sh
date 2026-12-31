#!/bin/sh
# Watchdog for echod on Iris: restarts echod if it dies, and keeps its log from filling /data.
# Started by S99techo5 and runs in the background.

PIDFILE=/var/run/echod.pid
CHECK_INTERVAL=10

# As the Echo Dot's techo5-logs does it: over 1 MB the log is copied to echod.log.1, in place of the last one,
# and emptied. echod has it open for appending, and goes on at its new end.
LOGFILE=/data/techo5-linux/echod.log
LOG_MAX=1048576

log() {
    echo "$(date '+%Y/%m/%d %H:%M:%S') watchdog: $1" >> "$LOGFILE"
}

limit_log() {
    [ -f "$LOGFILE" ] || return
    size=$(wc -c < "$LOGFILE")
    [ "$size" -gt $LOG_MAX ] || return
    # With no room for the copy, the log is emptied all the same.
    cp -f "$LOGFILE" "$LOGFILE.1" || rm -f "$LOGFILE.1"
    : > "$LOGFILE"
    log "the log was $size bytes; the older part is in $LOGFILE.1"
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
    start-stop-daemon -S -b -m -p $PIDFILE -a /bin/sh -- /rom/etc/init.d/S99techo5 run-echod
    log "echod restarted (pid $(cat $PIDFILE 2>/dev/null))"
}

# Give echod time to start up
sleep 30

while true; do
    sleep $CHECK_INTERVAL

    limit_log

    if ! ps | grep -q "[e]chod run"; then
        log "echod is dead"
        restart_echod
        sleep 30
    fi
done
