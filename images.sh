#!/bin/sh
set -eu

case ",${kiwi_profiles}," in
    *,livecd,*|*,livecd_kde,*) ;;
    *) exit 0 ;;
esac

# Finish the update jobs in the image, not in each fresh Live overlay.
systemd-sysusers
ldconfig -X
systemd-hwdb update
journalctl --update-catalog
/usr/lib/systemd/systemd-update-done
