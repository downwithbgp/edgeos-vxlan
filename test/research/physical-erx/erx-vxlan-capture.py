#!/usr/bin/env python
# AF_PACKET VXLAN capture inside the ER-X research namespace.
# Prints one sanitized text line per IPv6 VXLAN packet; no pcap is retained.
# Python 2.7; run as root inside the namespace, e.g.
#   ip netns exec vxres5 python2 erx-vxlan-capture.py mv5 12
import socket
import struct
import sys
import time

ifname = sys.argv[1] if len(sys.argv) > 1 else "mv5"
duration = int(sys.argv[2]) if len(sys.argv) > 2 else 8

sock = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3))
sock.bind((ifname, 0))
sock.settimeout(0.5)
end = time.time() + duration
count = 0


def mac(raw):
    return ":".join("%02x" % ord(c) for c in raw)


while time.time() < end:
    try:
        packet, _ = sock.recvfrom(65535)
    except socket.timeout:
        continue
    if len(packet) < 70:
        continue
    if struct.unpack("!H", packet[12:14])[0] != 0x86DD:
        continue
    ip6 = packet[14:54]
    if ip6[6] != 17:
        continue
    src = socket.inet_ntop(socket.AF_INET6, ip6[8:24])
    dst = socket.inet_ntop(socket.AF_INET6, ip6[24:40])
    sport, dport = struct.unpack("!HH", packet[54:58])
    if dport != 4789:
        continue
    vx = packet[62:70]
    vni = (ord(vx[4]) << 16) | (ord(vx[5]) << 8) | ord(vx[6])
    inner = packet[70:]
    if len(inner) < 14:
        continue
    iet = struct.unpack("!H", inner[12:14])[0]
    line = "outer=%s->%s udp=%d->%d vni=%d inner_eth=%s->%s type=0x%04x" % (
        src, dst, sport, dport, vni, mac(inner[6:12]), mac(inner[0:6]), iet)
    if iet == 0x86DD and len(inner) >= 54:
        i6 = inner[14:54]
        line += " inner6=%s->%s" % (
            socket.inet_ntop(socket.AF_INET6, i6[8:24]),
            socket.inet_ntop(socket.AF_INET6, i6[24:40]))
    elif iet == 0x0800 and len(inner) >= 34:
        i4 = inner[14:34]
        line += " inner4=%s->%s" % (
            socket.inet_ntoa(i4[12:16]), socket.inet_ntoa(i4[16:20]))
    print(line)
    count += 1

print("captured=%d" % count)
