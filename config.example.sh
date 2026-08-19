#!/usr/bin/env bash
# Copy to config.sh and edit. config.sh is gitignored.
#
#   cp config.example.sh config.sh

# Hostname the machine will take on first boot.
HOSTNAME_="ubuntu-server"

# Login account cloud-init creates. Gets passwordless sudo.
USERNAME_="admin"

# PUBLIC key (.pub) authorised for that account. Password login is disabled, so
# this is the ONLY way in -- if it is wrong you get a machine you cannot log
# into, and on a headless box that means reflashing.
SSH_PUBKEY_FILE="~/.ssh/id_ed25519.pub"

# IANA timezone, e.g. Etc/UTC, Europe/Berlin, America/New_York.
TIMEZONE_="Etc/UTC"

# Ubuntu release to fetch (bin/fetch-image.sh). Any release publishing a cloud
# image works: noble, jammy, ...
UBUNTU_RELEASE="noble"

# Networking is DHCP on every interface, deliberately. The NIC name on the
# target board is not knowable in advance (enp6s0 / eno1 / eth0 ...), and a
# static IP baked into an image is a good way to lose access to it. Assign a
# fixed address by MAC reservation on your router instead.
