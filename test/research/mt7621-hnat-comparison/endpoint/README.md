# Phase VIII-A endpoint tools

Research-only paced UDP generator and sequence-tracking receiver used to
separate the sender, the ER-X forwarding path and the host receive path.

## Build

```bash
cc -O2 -Wall -Wextra -o seqgen seqgen.c
cc -O2 -Wall -Wextra -o seqrecv seqrecv.c
```

## Sequence format

The first 8 payload bytes are a big-endian (network-order) unsigned 64-bit
sequence number starting at zero. The rest of the payload is zero. The
receiver tracks a 24-bit sequence bitmap, so a single run must stay below
16,777,216 packets.

## Usage

```bash
# sender: IPv4, 64 B payload, 5 s, 40,000 pps
seqgen -4 -d 203.0.113.2 -p 9000 -l 64 -t 5 -r 40000

# receiver: listen for 7 s on the same port
seqrecv -4 -p 9000 -t 7
```

`-r 0` sends as fast as the socket accepts. `seqgen` reports the
socket-accepted count; `seqrecv` reports received/unique/min/max sequence,
total and in-window loss, duplicates, per-second counts and received PPS.

## Calibration

`calibrate-endpoint.sh` reproduces the evidence under
`../evidence/endpoint/`:

```bash
./calibrate-endpoint.sh veth   ../evidence/endpoint
./calibrate-endpoint.sh routed ../evidence/endpoint   # p7a/p7b/vxres7 up
./calibrate-endpoint.sh fine   ../evidence/endpoint
./calibrate-endpoint.sh all    ../evidence/endpoint
```

The routed modes expect the Phase VII topology
(`test/research/mt7621-performance/topology.sh up` with
`ERX_HOST`, `HOST_IF` and `ERX_PARENT=switch0.65`). They do not change the
ER-X configuration.

## Measurement notes

- The sender's `sent` is the socket-accepted count; `errors` counts
  `EAGAIN`/`ENOBUFS` from `sendmmsg`. At high rates the sender can be
  socket-limited; the ER-X `eth1` counters are the wire reference.
- The receiver's `lost_total` assumes sequence zero is the first packet. If
  the receiver starts after the sender, `pre_window` records the gap before
  the first received packet.
- `per_sec` is printed unless `-q`; the calibration script keeps the full
  output under `raw/`.
- The same-host macvlan L2 topology is not a physical reference; see
  `../evidence/endpoint/direct-path-attempt.txt`.
