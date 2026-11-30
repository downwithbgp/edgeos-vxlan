/* Phase VIII-A research-only sequence-numbered UDP receiver.
 *
 * Usage:
 *   seqrecv -4|-6 -p <port> -t <seconds> [-a <bind-address>] [-q]
 *
 * Binds a UDP socket, receives with recvmmsg and counts the big-endian
 * 64-bit sequence number in the first 8 payload bytes. Reports:
 *   received, unique, min_seq, max_seq, lost_total, lost_in_window,
 *   pre_window, duplicates, too_large, elapsed, pps, per-second counts.
 *
 * Build: cc -O2 -Wall -Wextra -o seqrecv seqrecv.c
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define BITMAP_BITS (1u << 24)
#define BITMAP_BYTES (BITMAP_BITS / 8u)
#define MAX_BATCH 64
#define MAX_PAYLOAD 4096

static uint64_t mono_ns(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static int bitmap_test_set(unsigned char *bm, uint32_t bit)
{
    unsigned char mask = (unsigned char)(1u << (bit & 7u));
    unsigned char *p = &bm[bit >> 3];
    if (*p & mask)
        return 1;
    *p |= mask;
    return 0;
}

static uint64_t load_seq(const unsigned char *p)
{
    uint64_t v = 0;
    int i;
    for (i = 0; i < 8; i++)
        v = (v << 8) | p[i];
    return v;
}

static void usage(const char *prog)
{
    fprintf(stderr, "usage: %s -4|-6 -p <port> -t <seconds> [-a <addr>] [-q]\n",
            prog);
}

int main(int argc, char **argv)
{
    int family = AF_UNSPEC;
    const char *bind_addr = NULL;
    int port = 0;
    double duration = 0.0;
    int quiet = 0;
    int opt;

    while ((opt = getopt(argc, argv, "46p:t:a:q")) != -1) {
        switch (opt) {
        case '4': family = AF_INET; break;
        case '6': family = AF_INET6; break;
        case 'p': port = atoi(optarg); break;
        case 't': duration = atof(optarg); break;
        case 'a': bind_addr = optarg; break;
        case 'q': quiet = 1; break;
        default: usage(argv[0]); return 2;
        }
    }
    if (family == AF_UNSPEC || port <= 0 || duration <= 0) {
        usage(argv[0]);
        return 2;
    }

    int fd = socket(family, SOCK_DGRAM, 0);
    if (fd < 0) {
        perror("socket");
        return 1;
    }
    int rcvbuf = 32 * 1024 * 1024;
    if (setsockopt(fd, SOL_SOCKET, SO_RCVBUFFORCE, &rcvbuf, sizeof(rcvbuf)) < 0)
        (void)setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, sizeof(rcvbuf));

    struct sockaddr_storage ss;
    socklen_t slen;
    memset(&ss, 0, sizeof(ss));
    if (family == AF_INET) {
        struct sockaddr_in *s = (struct sockaddr_in *)&ss;
        s->sin_family = AF_INET;
        s->sin_port = htons((uint16_t)port);
        if (bind_addr && inet_pton(AF_INET, bind_addr, &s->sin_addr) != 1) {
            fprintf(stderr, "bad bind address\n");
            return 2;
        }
        slen = sizeof(*s);
    } else {
        struct sockaddr_in6 *s = (struct sockaddr_in6 *)&ss;
        s->sin6_family = AF_INET6;
        s->sin6_port = htons((uint16_t)port);
        if (bind_addr && inet_pton(AF_INET6, bind_addr, &s->sin6_addr) != 1) {
            fprintf(stderr, "bad bind address\n");
            return 2;
        }
        slen = sizeof(*s);
    }
    if (bind(fd, (struct sockaddr *)&ss, slen) < 0) {
        perror("bind");
        return 1;
    }

    unsigned char *bitmap = calloc(BITMAP_BYTES, 1);
    unsigned char payloads[MAX_BATCH][MAX_PAYLOAD];
    struct iovec iov[MAX_BATCH];
    struct mmsghdr msgs[MAX_BATCH];
    unsigned int per_sec_len = (unsigned int)(duration + 10);
    uint64_t *per_sec = calloc(per_sec_len, sizeof(*per_sec));
    if (!bitmap || !per_sec) {
        perror("calloc");
        return 1;
    }
    memset(msgs, 0, sizeof(msgs));
    for (int i = 0; i < MAX_BATCH; i++) {
        iov[i].iov_base = payloads[i];
        iov[i].iov_len = MAX_PAYLOAD;
        msgs[i].msg_hdr.msg_iov = &iov[i];
        msgs[i].msg_hdr.msg_iovlen = 1;
    }

    const uint64_t start = mono_ns();
    const uint64_t end = start + (uint64_t)((duration + 3.0) * 1e9);
    uint64_t first_pkt_ns = 0;
    uint64_t received = 0, unique = 0, duplicates = 0, too_large = 0;
    uint64_t min_seq = UINT64_MAX, max_seq = 0;
    uint64_t last_pkt_ns = 0;

    while (mono_ns() < end) {
        int n = recvmmsg(fd, msgs, MAX_BATCH, MSG_DONTWAIT, NULL);
        if (n <= 0) {
            if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK &&
                errno != EINTR) {
                perror("recvmmsg");
                break;
            }
            struct timespec pause = {0, 1000000};
            nanosleep(&pause, NULL);
            if (first_pkt_ns && mono_ns() - last_pkt_ns > 2000000000ULL)
                break;
            continue;
        }
        uint64_t now = mono_ns();
        for (int i = 0; i < n; i++) {
            unsigned int len = msgs[i].msg_len;
            if (len < 8) {
                too_large++;
                continue;
            }
            uint64_t seq = load_seq((const unsigned char *)msgs[i].msg_hdr.msg_iov[0].iov_base);
            received++;
            last_pkt_ns = now;
            if (!first_pkt_ns)
                first_pkt_ns = now;
            if (seq < min_seq)
                min_seq = seq;
            if (seq > max_seq)
                max_seq = seq;
            if (seq >= BITMAP_BITS) {
                too_large++;
                continue;
            }
            if (bitmap_test_set(bitmap, (uint32_t)seq))
                duplicates++;
            else
                unique++;
            uint64_t sec = (now - (first_pkt_ns ? first_pkt_ns : start)) / 1000000000ULL;
            if (sec < per_sec_len)
                per_sec[sec]++;
        }
    }

    double elapsed = first_pkt_ns ?
        (double)(last_pkt_ns - first_pkt_ns) / 1e9 : 0.0;
    if (min_seq == UINT64_MAX)
        min_seq = 0;
    uint64_t lost_total = 0, lost_window = 0, pre_window = 0;
    if (received > 0 && max_seq >= min_seq) {
        pre_window = min_seq;
        uint64_t window = max_seq - min_seq + 1;
        lost_window = window > unique ? window - unique : 0;
        uint64_t total = max_seq + 1;
        lost_total = total > unique ? total - unique : 0;
    }
    printf("received=%llu unique=%llu min_seq=%llu max_seq=%llu "
           "lost_total=%llu lost_in_window=%llu pre_window=%llu "
           "duplicates=%llu too_large=%llu elapsed=%.3f pps=%.0f "
           "family=%d payload_max=%d\n",
           (unsigned long long)received, (unsigned long long)unique,
           (unsigned long long)min_seq, (unsigned long long)max_seq,
           (unsigned long long)lost_total, (unsigned long long)lost_window,
           (unsigned long long)pre_window, (unsigned long long)duplicates,
           (unsigned long long)too_large, elapsed,
           elapsed > 0 ? (double)received / elapsed : 0.0,
           family == AF_INET ? 4 : 6, MAX_PAYLOAD);
    if (!quiet) {
        printf("per_sec=");
        for (unsigned int i = 0; i < per_sec_len; i++) {
            if (per_sec[i])
                printf("%u:%llu,", i, (unsigned long long)per_sec[i]);
        }
        printf("\n");
    }
    return 0;
}
