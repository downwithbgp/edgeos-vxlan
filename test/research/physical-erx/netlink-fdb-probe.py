#!/usr/bin/env python
# AF_BRIDGE FDB diagnostic for the isolated H2 namespace.
# Dumps FDB entries, then optionally adds/verifies/deletes one fake remote MAC.
# This is a capability probe, not part of the EVPN forwarding path.
# Python 2.7; run inside vxr5a after h2-capabilities.sh has left the topology up:
#   ip netns exec vxr5a python2 netlink-fdb-probe.py --keep
#   ip netns exec vxr5a ip -f bridge neigh show dev vx5a
#   ip netns exec vxr5a python2 netlink-fdb-probe.py
# The raw AF_BRIDGE dump may be empty on the vendor 4.14/old-iproute target;
# the ip -f bridge view and brctl showmacs are the reliable state checks.
import os
import socket
import struct
import sys

NETLINK_ROUTE = 0
RTM_NEWNEIGH = 28
RTM_DELNEIGH = 29
RTM_GETNEIGH = 30
NLM_F_REQUEST = 0x01
NLM_F_ACK = 0x04
NLM_F_REPLACE = 0x100
NLM_F_CREATE = 0x400
NLM_F_DUMP = 0x300
NLM_F_APPEND = 0x800
AF_BRIDGE = 7
AF_INET6 = 10

NDA_DST = 1
NDA_LLADDR = 2
NDA_VNI = 7
NDA_MASTER = 9
NDA_SRC_VNI = 11

NTF_SELF = 0x02
NTF_MASTER = 0x04
NTF_EXT_LEARNED = 0x10
NUD_REACHABLE = 0x02
NUD_NOARP = 0x40
NUD_PERMANENT = 0x80

NLMSG_HDR = struct.Struct("=IHHII")
NDMSG = struct.Struct("=BBhiHBB")


def align(n):
    return (n + 3) & ~3


def ifindex(name):
    path = "/sys/class/net/%s/ifindex" % name
    with open(path) as handle:
        return int(handle.read().strip())


def ifname(idx):
    base = "/sys/class/net"
    try:
        for name in os.listdir(base):
            with open(os.path.join(base, name, "ifindex")) as handle:
                if int(handle.read().strip()) == idx:
                    return name
    except Exception:
        pass
    return "if%d" % idx


def attr(atype, payload):
    length = 4 + len(payload)
    return struct.pack("=HH", length, atype) + payload + b"\x00" * (align(length) - length)


def msg(mtype, flags, seq, payload):
    return NLMSG_HDR.pack(16 + len(payload), mtype, flags, seq, 0) + payload


def ndmsg(ifindex, state=0, flags=0, ntype=0):
    return NDMSG.pack(AF_BRIDGE, 0, 0, ifindex, state, flags, ntype)


def recv_ack(sock):
    data = sock.recv(65535)
    off = 0
    while off + 16 <= len(data):
        length, mtype, mflags, seq, pid = NLMSG_HDR.unpack_from(data, off)
        if mtype == 2:
            return struct.unpack_from("=i", data, off + 16)[0]
        off += align(length)
    return None


def dump(sock, ifindex):
    sock.sendto(msg(RTM_GETNEIGH, NLM_F_REQUEST | NLM_F_DUMP, 1, ndmsg(ifindex)), (0, 0))
    entries = []
    while True:
        data = sock.recv(65535)
        off = 0
        done = False
        while off + 16 <= len(data):
            length, mtype, mflags, seq, pid = NLMSG_HDR.unpack_from(data, off)
            if mtype == 3:
                done = True
                break
            if mtype == 2:
                err = struct.unpack_from("=i", data, off + 16)[0]
                raise RuntimeError("netlink dump error %d" % err)
            if mtype == RTM_NEWNEIGH:
                fam, pad1, pad2, ifindex, state, flags, ntype = NDMSG.unpack_from(data, off + 16)
                if fam == AF_BRIDGE:
                    attrs = {}
                    aoff = off + 16 + NDMSG.size
                    end = off + length
                    while aoff + 4 <= end:
                        alen, atype = struct.unpack_from("=HH", data, aoff)
                        if alen < 4:
                            break
                        attrs[atype & 0x3fff] = data[aoff + 4:aoff + alen]
                        aoff += align(alen)
                    entries.append((ifindex, state, flags, ntype, attrs))
            off += align(length)
        if done:
            break
    return entries


def describe(entry):
    ifindex, state, flags, ntype, attrs = entry
    try:
        name = ifname(ifindex)
    except Exception:
        name = "if%d" % ifindex
    parts = ["dev=%s" % name, "state=0x%02x" % state, "flags=0x%02x" % flags]
    if NDA_LLADDR in attrs:
        parts.append("mac=" + ":".join("%02x" % ord(c) for c in attrs[NDA_LLADDR]))
    if NDA_DST in attrs:
        if len(attrs[NDA_DST]) == 16:
            parts.append("dst=" + socket.inet_ntop(AF_INET6, attrs[NDA_DST]))
        elif len(attrs[NDA_DST]) == 4:
            parts.append("dst=" + socket.inet_ntop(socket.AF_INET, attrs[NDA_DST]))
        else:
            parts.append("dst_len=%d" % len(attrs[NDA_DST]))
    if NDA_VNI in attrs:
        parts.append("vni=%d" % struct.unpack("=I", attrs[NDA_VNI])[0])
    if NDA_SRC_VNI in attrs:
        parts.append("src_vni=%d" % struct.unpack("=I", attrs[NDA_SRC_VNI])[0])
    if NDA_MASTER in attrs:
        master = struct.unpack("=I", attrs[NDA_MASTER])[0]
        try:
            mname = ifname(master)
        except Exception:
            mname = "if%d" % master
        parts.append("master=%s" % mname)
    return " ".join(parts)


def make_payload(ifindex, master, mac, vni, dst, state, flags, src_vni=None):
    payload = ndmsg(ifindex, state, flags, 0)
    payload += attr(NDA_LLADDR, mac)
    payload += attr(NDA_MASTER, struct.pack("=I", master))
    if vni is not None:
        payload += attr(NDA_VNI, struct.pack("=I", vni))
    if src_vni is not None:
        payload += attr(NDA_SRC_VNI, struct.pack("=I", src_vni))
    payload += attr(NDA_DST, socket.inet_pton(AF_INET6, dst))
    return payload


def main():
    sock = socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, NETLINK_ROUTE)
    sock.bind((0, 0))
    sock.settimeout(3)

    vxlan = ifindex("vx5a")
    bridge = ifindex("br5a")
    print("vx5a_ifindex=%d br5a_ifindex=%d" % (vxlan, bridge))
    print("===AF_BRIDGE DUMP BEFORE vx5a===")
    for entry in dump(sock, vxlan):
        print(describe(entry))
    print("===AF_BRIDGE DUMP BEFORE br5a===")
    for entry in dump(sock, bridge):
        print(describe(entry))

    mac = "\x02\x00\x00\x00\x05\x01"
    dst = "2001:db8:5::2"
    add_payload = make_payload(vxlan, bridge, mac, 5001, dst,
                               NUD_REACHABLE,
                               NTF_MASTER | NTF_SELF | NTF_EXT_LEARNED)
    sock.sendto(msg(RTM_NEWNEIGH, NLM_F_REQUEST | NLM_F_CREATE | NLM_F_REPLACE | NLM_F_ACK, 2, add_payload), (0, 0))
    err = recv_ack(sock)
    print("===ADD REMOTE MAC RC=%r===" % err)
    print("===AF_BRIDGE DUMP AFTER ADD vx5a===")
    for entry in dump(sock, vxlan):
        line = describe(entry)
        if "02:00:00:00:05:01" in line:
            print("FAKE " + line)
        else:
            print(line)

    if "--keep" in sys.argv:
        print("===KEEPING ENTRY===")
    else:
        del_payload = make_payload(vxlan, bridge, mac, 5001, dst,
                                   NUD_REACHABLE,
                                   NTF_MASTER | NTF_SELF | NTF_EXT_LEARNED)
        sock.sendto(msg(RTM_DELNEIGH, NLM_F_REQUEST | NLM_F_ACK, 3, del_payload), (0, 0))
        err = recv_ack(sock)
        print("===DELETE REMOTE MAC RC=%r===" % err)
        print("===AF_BRIDGE DUMP AFTER DELETE vx5a===")
        for entry in dump(sock, vxlan):
            line = describe(entry)
            if "02:00:00:00:05:01" in line:
                print("FAKE " + line)
    print("===PROBE COMPLETE===")


if __name__ == "__main__":
    main()
