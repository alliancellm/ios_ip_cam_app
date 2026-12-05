#!/bin/sh
# KeepAlive LaunchDaemon bunu çalıştırır; uygulama ölmüşse yeniden açar.
# DOĞRULA: uiopen (palera1n'de "uikittools" paketi) mevcut ve daemon'dan çağrılabilir olmalı.
while true; do
  pgrep -x CamApp >/dev/null || /var/jb/usr/bin/uiopen --bundleid com.local.camapp
  sleep 20
done
