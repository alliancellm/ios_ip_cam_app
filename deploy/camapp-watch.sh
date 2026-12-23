#!/bin/sh
# Run by a KeepAlive LaunchDaemon; relaunches the app if it exits.
# Requirement: "uikittools" package (uiopen) on palera1n / rootless JB.
UIOPEN="/var/jb/usr/bin/uiopen"
while true; do
  if ! pgrep -x CamApp >/dev/null 2>&1; then
    [ -x "$UIOPEN" ] && "$UIOPEN" --bundleid com.local.camapp >/dev/null 2>&1
  fi
  sleep 20
done
