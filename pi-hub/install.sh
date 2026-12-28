#!/bin/sh
# Installs or updates the hub on a Raspberry Pi. From a Mac: ./install.sh you@pixturehub.local
# On the Pi itself: sudo ./install.sh
set -e
cd "$(dirname "$0")"

if [ -n "$1" ]; then
    echo "Copying the hub to $1…"
    # The first connection copies the files; the second installs them and starts setup.
    COPYFILE_DISABLE=1 tar -czf - --exclude __pycache__ install.sh pixturehub.sh pixturehub.service pixturehub \
        | ssh "$1" 'rm -rf ~/pixturehub-install && mkdir ~/pixturehub-install && tar -xzf - -C ~/pixturehub-install'
    exec ssh -t "$1" 'sudo sh ~/pixturehub-install/install.sh && rm -rf ~/pixturehub-install && pixturehub setup'
fi

[ "$(id -u)" = 0 ] || { echo "Run this with sudo, or give it the Pi's address: ./install.sh you@pixturehub.local"; exit 1; }
[ "$(uname -s)" = Linux ] || { echo "This part runs on the Pi. From a Mac: ./install.sh you@pixturehub.local"; exit 1; }

apt-get update -qq
apt-get install -y -qq python3 python3-websocket iproute2
# For the morning screen. The hub does everything else without them.
apt-get install -y -qq python3-pil python3-icalendar python3-recurring-ical-events fonts-inter tzdata \
    || echo "The morning screen's parts didn't install, so it won't work. Run this again to retry."
id pixturehub >/dev/null 2>&1 || useradd --system --home-dir /var/lib/pixturehub --shell /usr/sbin/nologin pixturehub
install -d -o pixturehub -g pixturehub -m 700 /var/lib/pixturehub

rm -rf /opt/pixturehub.new
mkdir -p /opt/pixturehub.new
cp -R pixturehub /opt/pixturehub.new/
rm -rf /opt/pixturehub
mv /opt/pixturehub.new /opt/pixturehub
install -m 755 pixturehub.sh /usr/local/bin/pixturehub
install -m 644 pixturehub.service /etc/systemd/system/pixturehub.service
systemctl daemon-reload
systemctl enable pixturehub
systemctl restart pixturehub
echo "The hub is installed."
