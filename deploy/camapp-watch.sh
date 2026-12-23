#!/bin/sh
# KeepAlive LaunchDaemon bunu çalıştırır; uygulama ölmüşse yeniden açar.
# Gereksinim: palera1n / rootless JB ortamında "uikittools" paketi (uiopen).
UIOPEN="/var/jb/usr/bin/uiopen"
while true; do
  if ! pgrep -x CamApp >/dev/null 2>&1; then
    [ -x "$UIOPEN" ] && "$UIOPEN" --bundleid com.local.camapp >/dev/null 2>&1
  fi
  sleep 20
done
