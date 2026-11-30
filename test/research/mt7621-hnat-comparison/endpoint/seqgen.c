/* Phase VIII-A research-only paced UDP generator with sequence numbers.
 *
 * Usage:
 *   seqgen -4|-6 -d <dst> -p <port> -l <payload> -t <seconds> -r <pps>
 *          [-s <src>] [-S <srcport>] [-b <batch>] [-o 0|1] [-q]
 *
 * The first 8 payload bytes are a big-endian 64-bit sequence number starting
 * at zero. target_pps 0 sends as fast as the socket accepts. The sender
 * reports the socket-accepted count; the receiver and the interface counters
 * provide the received count.
 *
 * Build: cc -O2 -Wall -Wextra -D_GNU_SOURCE -o seqgen seqgen.c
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

#define MAX_BATCH 256

static uint64_t mono_ns(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static void sleep_until_ns(uint64_t deadline)
{
    struct timespec ts;
    ts.tv_sec = (time_t)(deadline / 1000000000ULL);
    ts.tv_nsec = (long)(deadline % 1000000000ULL);
    while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ts, NULL) == EINTR)
        ;
}

static void store_seq(unsigned char *p, uint64_t seq)
{
    int i;
    for (i = 0; i < 8; i++)
        p[i] = (unsigned char)((seq >> (56 - 8 * i)) & 0xff);
}

static void usage(const char *prog)
{
    fprintf(stderr,
            "usage: %s -4|-6 -d <dst> -p <port> -l <payload> -t <seconds> "
            "-r <pps> [-s <src>] [-S <srcport>] [-b <batch>] [-o 0|1] [-q]\n",
            prog);
}

int main(int argc, char **argv)
{
    int family = AF_UNSPEC;
    const char *dst = NULL;
    const char *src = NULL;
    int port = 0;
    int src_port = 0;
    int payload_len = 0;
    double duration = 0.0;
    double target_pps = 0.0;
    int batch = 16;
    int use_options = 0;
    int quiet = 0;
    int opt;

    while ((opt = getopt(argc, argv, "46d:p:l:t:r:s:S:b:o:q")) != -1) {
        switch (opt) {
        case '4': family = AF_INET; break;
        case '6': family = AF_INET6; break;
        case 'd': dst = optarg; break;
        case 'p': port = atoi(optarg); break;
        case 'l': payload_len = atoi(optarg); break;
        case 't': duration = atof(optarg); break;
        case 'r': target_pps = atof(optarg); break;
        case 's': src = optarg; break;
        case 'S': src_port = atoi(optarg); break;
        case 'b': batch = atoi(optarg); break;
        case 'o': use_options = atoi(optarg); break;
        case 'q': quiet = 1; break;
        default: usage(argv[0]); return 2;
        }
    }
    if (family == AF_UNSPEC || !dst || port <= 0 || payload_len < 8 ||
        duration <= 0 || target_pps < 0 || batch < 1 || batch > MAX_BATCH) {
        usage(argv[0]);
        return 2;
    }

    int fd = socket(family, SOCK_DGRAM, 0);
    if (fd < 0) {
        perror("socket");
        return 1;
    }
    int sndbuf = 8 * 1024 * 1024;
    (void)setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof(sndbuf));
    if (use_options) {
        unsigned char optbuf[7] = {7, 7, 4, 0, 0, 0, 0}; /* IPOPT_RR */
        if (family != AF_INET) {
            fprintf(stderr, "-o is IPv4-only\n");
            return 2;
        }
        if (setsockopt(fd, IPPROTO_IP, IP_OPTIONS, optbuf, sizeof(optbuf)) < 0) {
            perror("IP_OPTIONS");
            return 1;
        }
    }

    struct sockaddr_storage dst_ss;
    socklen_t dst_len;
    memset(&dst_ss, 0, sizeof(dst_ss));
    if (family == AF_INET) {
        struct sockaddr_in *d = (struct sockaddr_in *)&dst_ss;
        d->sin_family = AF_INET;
        d->sin_port = htons((uint16_t)port);
        if (inet_pton(AF_INET, dst, &d->sin_addr) != 1) {
            fprintf(stderr, "bad destination\n");
            return 2;
        }
        dst_len = sizeof(*d);
    } else {
        struct sockaddr_in6 *d = (struct sockaddr_in6 *)&dst_ss;
        d->sin6_family = AF_INET6;
        d->sin6_port = htons((uint16_t)port);
        if (inet_pton(AF_INET6, dst, &d->sin6_addr) != 1) {
            fprintf(stderr, "bad destination\n");
            return 2;
        }
        dst_len = sizeof(*d);
    }

    if (src || src_port) {
        struct sockaddr_storage src_ss;
        socklen_t src_len;
        memset(&src_ss, 0, sizeof(src_ss));
        if (family == AF_INET) {
            struct sockaddr_in *s = (struct sockaddr_in *)&src_ss;
            s->sin_family = AF_INET;
            s->sin_port = htons((uint16_t)src_port);
            if (src && inet_pton(AF_INET, src, &s->sin_addr) != 1) {
                fprintf(stderr, "bad source\n");
                return 2;
            }
            src_len = sizeof(*s);
        } else {
            struct sockaddr_in6 *s = (struct sockaddr_in6 *)&src_ss;
            s->sin6_family = AF_INET6;
            s->sin6_port = htons((uint16_t)src_port);
            if (src && inet_pton(AF_INET6, src, &s->sin6_addr) != 1) {
                fprintf(stderr, "bad source\n");
                return 2;
            }
            src_len = sizeof(*s);
        }
        if (bind(fd, (struct sockaddr *)&src_ss, src_len) < 0) {
            perror("bind");
            return 1;
        }
    }

    unsigned char *payloads = calloc((size_t)batch * (size_t)payload_len, 1);
    struct iovec *iov = calloc((size_t)batch, sizeof(*iov));
    struct mmsghdr *msgs = calloc((size_t)batch, sizeof(*msgs));
    if (!payloads || !iov || !msgs) {
        perror("calloc");
        return 1;
    }
    for (int i = 0; i < batch; i++) {
        iov[i].iov_base = payloads + (size_t)i * (size_t)payload_len;
        iov[i].iov_len = (size_t)payload_len;
        msgs[i].msg_hdr.msg_iov = &iov[i];
        msgs[i].msg_hdr.msg_iovlen = 1;
        msgs[i].msg_hdr.msg_name = &dst_ss;
        msgs[i].msg_hdr.msg_namelen = dst_len;
    }

    const uint64_t start = mono_ns();
    const uint64_t duration_ns = (uint64_t)(duration * 1e9);
    uint64_t sent = 0;
    uint64_t errors = 0;

    for (;;) {
        uint64_t now = mono_ns();
        uint64_t elapsed = now - start;
        int n;
        if (elapsed >= duration_ns)
            break;
        if (target_pps <= 0.0) {
            n = batch;
        } else {
            uint64_t due = (uint64_t)((double)elapsed * target_pps / 1e9);
            if (due <= sent) {
                uint64_t next = start +
                    (uint64_t)((double)(sent + 1) * 1e9 / target_pps);
                if (next > now)
                    sleep_until_ns(next);
                continue;
            }
            uint64_t want = due - sent;
            n = want > (uint64_t)batch ? batch : (int)want;
        }
        for (int i = 0; i < n; i++)
            store_seq((unsigned char *)iov[i].iov_base, sent + (uint64_t)i);
        int m = sendmmsg(fd, msgs, (unsigned int)n, MSG_DONTWAIT);
        if (m > 0) {
            sent += (uint64_t)m;
        } else {
            errors++;
            if (errno != EAGAIN && errno != ENOBUFS && errno != EWOULDBLOCK) {
                perror("sendmmsg");
                break;
            }
            struct timespec pause = {0, 100000};
            nanosleep(&pause, NULL);
        }
    }

    double elapsed = (double)(mono_ns() - start) / 1e9;
    if (!quiet) {
        printf("sent=%llu errors=%llu elapsed=%.3f pps=%.0f family=%d "
               "payload=%d target_pps=%.0f batch=%d options=%d\n",
               (unsigned long long)sent, (unsigned long long)errors, elapsed,
               elapsed > 0 ? (double)sent / elapsed : 0.0,
               family == AF_INET ? 4 : 6, payload_len, target_pps, batch,
               use_options);
    }
    return 0;
}
