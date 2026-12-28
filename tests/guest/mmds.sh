# Asks the metadata service everything a guest may ask and prints the answers;
# init runs this as /extra.sh. The host changes the store when it reads
# "guest waiting". t.mmds is the service's address, t.version V1 or V2.
at=$(arg t.mmds)
if [ -z "$at" ]; then echo "guest waiting"; sleep 30; fi
ip addr add 172.16.0.2/24 dev eth0; ip link set eth0 up
ip addr add 172.16.1.2/24 dev eth1; ip link set eth1 up
ip route add 169.254.0.0/16 dev eth0
# The service keeps the connection open, so `nc` stops when the time is up.
raw() { echo ">>> guest $1"; printf "$1" | { cat; usleep 50000; } | timeout 1 nc "$at" 80 | tr -d '\r'; echo; }
get() { raw "GET $1 HTTP/1.1\r\n$2\r\n"; }
ask() { wget -q -O - --header "X-metadata-token: $token" "$@"; }

check mmds-arp arping -q -c 1 -w 2 -I eth0 "$at"
check mmds-only-where-allowed sh -c "! arping -q -c 1 -w 1 -I eth1 $at"
echo ">>> guest neighbour"; ip neigh show to "$at" | cut -d' ' -f1-5

# Tokens. Their text is random, so only its length is shown.
raw "PUT /latest/api/token HTTP/1.1\r\n\r\n"
raw "PUT /latest/api/token HTTP/1.1\r\nX-metadata-token-ttl-seconds: 0\r\n\r\n"
raw "PUT /latest/api/token HTTP/1.1\r\nX-metadata-token-ttl-seconds: 21601\r\n\r\n"
raw "PUT /latest/api/token HTTP/1.1\r\nX-metadata-token-ttl-seconds: x\r\n\r\n"
raw "PUT /latest/api/token HTTP/1.1\r\nX-Forwarded-For: 1.2.3.4\r\nX-metadata-token-ttl-seconds: 60\r\n\r\n"
raw "PUT /other HTTP/1.1\r\nX-metadata-token-ttl-seconds: 60\r\n\r\n"
raw "PUT /latest/api/token HTTP/1.1\r\nX-aws-ec2-metadata-token-ttl-seconds: 60\r\n\r\n" | sed 's/^\([A-Za-z0-9+/=]\{40,\}\)$/a token/'
new_token() { printf "PUT /latest/api/token HTTP/1.1\r\nX-metadata-token-ttl-seconds: $1\r\n\r\n" | { cat; usleep 50000; } | timeout 1 nc "$at" 80 | tail -n 1; }
token=$(new_token 60); short=$(new_token 1)
echo ">>> guest token length"; echo "${#token}"

T="X-metadata-token: $token\r\n"
hidden() { sed "s|$token|TOKEN|g"; }
get / | hidden
get / "X-metadata-token: wrong\r\n"
sleep 1
get / "X-metadata-token: $short\r\n" | sed "s|$short|EXPIRED|g"
for path in / /name /name/ /name/first //name//first /age /list /list/0 /list/1 /list/9 /empty /none /on /a~1b /deep/er /unicode; do
  get "$path" "$T" | hidden
  get "$path" "X-aws-ec2-metadata-token: $token\r\nAccept: application/json\r\n" | hidden
done
get "http://$at/name/first" "$T" | hidden
get "nothing" "$T" | hidden
raw "GET /age HTTP/1.0\r\n$T\r\n" | hidden
raw "GET /age HTTP/2.0\r\n$T\r\n" | hidden
raw "POST /age HTTP/1.1\r\n$T\r\n" | hidden
raw "DELETE /age HTTP/1.1\r\n$T\r\n" | hidden
raw "PATCH /age HTTP/1.1\r\n$T\r\n" | hidden
raw "GET /age HTTP/1.1\r\nBroken\r\n\r\n"
get /age "${T}Accept: text/html\r\n" | hidden
get /age "${T}Accept-Encoding: identity;q=0\r\n" | hidden
raw "GET /on HTTP/1.1\r\n$T\r\nGET /age HTTP/1.1\r\n$T\r\n" | hidden

# More than one segment each way, many clients at once, and a long series.
ask --header "X-Filler: $(head -c 900 /dev/zero | tr '\0' f)" "http://$at/big" > /big
check mmds-big test "$(wc -c < /big)" = 40000
md5sum < /big
for n in $(seq 20); do ask "http://$at/name/first" > /many.$n & done; wait
check mmds-many-clients test "$(cat /many.* | sed 's/John/x/g')" = "$(printf 'x%.0s' $(seq 20))"
now() { cut -d' ' -f1 /proc/uptime; }
a=$(now); for _ in $(seq 100); do ask "http://$at/name/first" > /dev/null; done
echo "mmds-time 100 requests $(awk "BEGIN{print $(now)-$a}") s"

echo "guest waiting"
for _ in $(seq 100); do [ "$(ask "http://$at/changed" 2> /dev/null)" = yes ] && break; usleep 50000; done
get / "$T" | hidden
get /name "${T}Accept: application/json\r\n" | hidden
[ -z "$(ask "http://$at/big")" ] && return
# The service sends again what gets lost, even if the guest is silent.
ask "http://$at/big" > /again & asked=$!
sleep 1; ip link set eth0 down
check mmds-cut-midway test "$(wc -c < /again)" -lt 40000
sleep 1; ip link set eth0 up; ip route add 169.254.0.0/16 dev eth0
wait $asked
check mmds-lost-frames cmp /big /again
