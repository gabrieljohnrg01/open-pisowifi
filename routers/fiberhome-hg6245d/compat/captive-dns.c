/* Minimal captive-portal DNS responder for unauthorized guests.
 * Replies 10.0.0.1 (TTL 10s) to IPv4 A queries and NODATA to AAAA/other queries.
 */
#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static volatile sig_atomic_t running = 1;
static void on_sig(int s) { (void)s; running = 0; }

int main(int argc, char **argv) {
    const char *bind_ip = (argc > 1 && argv[1][0]) ? argv[1] : "10.0.0.1";
    int port = (argc > 2) ? atoi(argv[2]) : 5353;
    const char *reply_ip_str = (argc > 3 && argv[3][0]) ? argv[3] : bind_ip;

    struct in_addr bind_addr, reply_addr;
    if (inet_pton(AF_INET, bind_ip, &bind_addr) != 1 ||
        inet_pton(AF_INET, reply_ip_str, &reply_addr) != 1 ||
        port <= 0 || port > 65535) {
        return 2;
    }

    signal(SIGTERM, on_sig);
    signal(SIGINT, on_sig);

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return 1;

    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));

    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons((uint16_t)port);
    sa.sin_addr = bind_addr;

    if (bind(fd, (struct sockaddr *)&sa, sizeof(sa)) < 0) {
        close(fd);
        return 1;
    }

    uint8_t req[512], rsp[512];
    while (running) {
        struct sockaddr_in peer;
        socklen_t plen = sizeof(peer);
        ssize_t n = recvfrom(fd, req, sizeof(req), 0, (struct sockaddr *)&peer, &plen);
        if (n < 12) continue;
        if (req[2] & 0x80) continue; /* ignore responses */

        /* Walk QNAME starting at byte 12 */
        size_t pos = 12;
        while (pos < (size_t)n) {
            uint8_t len = req[pos];
            if (len == 0) { pos++; break; }
            if ((len & 0xC0) != 0) { pos = (size_t)n; break; }
            pos += 1 + len;
        }
        if (pos + 4 > (size_t)n) continue;

        uint16_t qtype = (uint16_t)((req[pos] << 8) | req[pos + 1]);
        uint16_t qclass = (uint16_t)((req[pos + 2] << 8) | req[pos + 3]);
        size_t qend = pos + 4;
        if (qend + 16 > sizeof(rsp)) continue;

        memcpy(rsp, req, qend);
        rsp[2] = (uint8_t)(0x80 | (req[2] & 0x01)); /* QR=1, preserve RD */
        rsp[3] = 0x80;                              /* RA=1, RCODE=0 */
        rsp[4] = 0; rsp[5] = 1;                     /* QDCOUNT=1 */
        rsp[6] = 0; rsp[7] = 0;                     /* ANCOUNT=0 */
        rsp[8] = 0; rsp[9] = 0;                     /* NSCOUNT=0 */
        rsp[10] = 0; rsp[11] = 0;                   /* ARCOUNT=0 */

        size_t out_len = qend;
        if (qclass == 1 && (qtype == 1 || qtype == 255)) {
            rsp[7] = 1; /* ANCOUNT=1 */
            uint8_t *a = rsp + qend;
            a[0] = 0xC0; a[1] = 0x0C; /* pointer to QNAME at offset 12 */
            a[2] = 0x00; a[3] = 0x01; /* TYPE A */
            a[4] = 0x00; a[5] = 0x01; /* CLASS IN */
            a[6] = 0x00; a[7] = 0x00; a[8] = 0x00; a[9] = 0x0A; /* TTL 10s */
            a[10] = 0x00; a[11] = 0x04; /* RDLENGTH 4 */
            memcpy(a + 12, &reply_addr.s_addr, 4);
            out_len += 16;
        }

        sendto(fd, rsp, out_len, 0, (struct sockaddr *)&peer, plen);
    }

    close(fd);
    return 0;
}
