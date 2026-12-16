#!/bin/sh
umask 077
directory=$1
shift

cleanup() {
    /bin/rm -rf "$directory/Tests.xcresult" "$directory/Command.xctestrun" \
        "$directory/requests" "$directory/next" "$directory/ready"
    if [ -d "$directory" ]; then
        : > "$directory/ended"
    fi
}
trap cleanup EXIT

"$@" &
runner=$!
while kill -0 "$runner" 2>/dev/null; do
    if [ -f "$directory/stop" ] || [ ! -d "$directory" ]; then
        /bin/sleep 1
        kill -TERM "$runner" 2>/dev/null
        /bin/sleep 1
        kill -KILL "$runner" 2>/dev/null
        break
    fi
    /bin/sleep 1
done
wait "$runner"
