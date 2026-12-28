#!/bin/sh
# Installed as /usr/local/bin/pixturehub. Runs a command as the hub's own user, with the hub paused if need be.
[ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
cd /opt/pixturehub || exit 1
case "$1" in
    setup|add-tv|remove-tv|morning)
        systemctl stop pixturehub
        trap 'systemctl start pixturehub' EXIT
        trap : INT
        ;;
    log) exec journalctl -u pixturehub -n 100 -f ;;
esac
runuser -u pixturehub -- python3 -m pixturehub "$@"
