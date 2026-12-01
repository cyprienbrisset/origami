#!/bin/sh
# Une connexion : lit le port demandé, puis relie le flux au service de la VM.
read -r port
case "$port" in
    ''|*[!0-9]*) exit 1 ;;
esac
[ "$port" -ge 1 ] && [ "$port" -le 65535 ] || exit 1
exec socat -t 86400 - TCP:127.0.0.1:"$port"
