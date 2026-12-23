/* netshd: TCP shell daemon with a real PTY per connection.
 * usage: netshd <port>
 *
 * For each accepted connection a new devpts PTY is allocated
 * (/tmp/ptsnew/ptmx, which term.sh mounts with newinstance,ptmxmode=0666)
 * and a child runs "/tmp/own/busybox sh -i" with the pty slave as its
 * controlling terminal; the parent relays socket <-> pty master.
 *
 * busybox ash needs a real controlling tty: without one it exits silently
 * on EOF, which is why the old dup2(socket)+exec version produced no output.
 */
typedef signed int s32;
typedef unsigned int u32;
typedef unsigned short u16;
typedef unsigned char u8;

static inline s32 sc0(s32 n) {
    register s32 r7 __asm__("r7") = n;
    register s32 r0 __asm__("r0");
    __asm__ volatile("svc #0" : "=r"(r0) : "r"(r7) : "memory");
    return r0;
}
static inline s32 sc1(s32 n, s32 a0) {
    register s32 r0 __asm__("r0") = a0;
    register s32 r7 __asm__("r7") = n;
    __asm__ volatile("svc #0" : "+r"(r0) : "r"(r7) : "memory");
    return r0;
}
static inline s32 sc2(s32 n, s32 a0, s32 a1) {
    register s32 r0 __asm__("r0") = a0;
    register s32 r1 __asm__("r1") = a1;
    register s32 r7 __asm__("r7") = n;
    __asm__ volatile("svc #0" : "+r"(r0) : "r"(r1), "r"(r7) : "memory");
    return r0;
}
static inline s32 sc3(s32 n, s32 a0, s32 a1, s32 a2) {
    register s32 r0 __asm__("r0") = a0;
    register s32 r1 __asm__("r1") = a1;
    register s32 r2 __asm__("r2") = a2;
    register s32 r7 __asm__("r7") = n;
    __asm__ volatile("svc #0" : "+r"(r0) : "r"(r1), "r"(r2), "r"(r7) : "memory");
    return r0;
}
static inline s32 sc5(s32 n, s32 a0, s32 a1, s32 a2, s32 a3, s32 a4) {
    register s32 r0 __asm__("r0") = a0;
    register s32 r1 __asm__("r1") = a1;
    register s32 r2 __asm__("r2") = a2;
    register s32 r3 __asm__("r3") = a3;
    register s32 r4 __asm__("r4") = a4;
    register s32 r7 __asm__("r7") = n;
    __asm__ volatile("svc #0" : "+r"(r0) : "r"(r1), "r"(r2), "r"(r3), "r"(r4), "r"(r7) : "memory");
    return r0;
}

#define SYS_exit       1
#define SYS_fork       2
#define SYS_read       3
#define SYS_write      4
#define SYS_open       5
#define SYS_close      6
#define SYS_execve    11
#define SYS_ioctl     54
#define SYS_dup2      63
#define SYS_setsid    66
#define SYS_poll     168
#define SYS_exit_group 248
#define SYS_mount    21
#define SYS_chmod    15
#define SYS_mkdir    39
#define SYS_pread64 180
#define SYS_socket   281
#define SYS_bind     282
#define SYS_listen   284
#define SYS_accept   285

#define O_RDWR    2
#define O_NOCTTY  0x100

#define TIOCGPTN   0x80045430u
#define TIOCSPTLCK 0x40045431u
#define TIOCSCTTY  0x540eu
#define TIOCSWINSZ 0x5414u

struct pollfd { s32 fd; short events; short revents; };
struct winsize { u16 row, col, xpixel, ypixel; };

static s32 g_stage = 0;
static s32 g_err = 0;
static s32 g_bb_fd = -1;
static s32 g_mat_n = 0;
static s32 g_mat_er = 0;
static u8  g_bb_store[2000000];   /* BSS: cached busybox binary */
static s32 g_bb_len = 0;
static s32 write_all(s32 fd, const u8 *p, s32 n);

/* Keep a copy of busybox alive in memory: the app session's /tmp can be
 * wiped when the session that started us exits, so re-create
 * /tmp/own/busybox from the held fd whenever it is missing. */
static void materialize_busybox(void) {
    sc2(SYS_mkdir, (s32)"/tmp", 0777);
    sc2(SYS_mkdir, (s32)"/tmp/own", 0755);
    s32 fd = sc3(SYS_open, (s32)"/tmp/own/busybox", 0x241, 0755);
    if (fd < 0) { g_mat_er = -fd; return; }
    g_mat_n = 0; g_mat_er = 0;
    if (g_bb_len > 0) {
        if (write_all(fd, g_bb_store, g_bb_len) < 0) g_mat_er = 0x7777;
        else g_mat_n = g_bb_len;
    }
    sc1(SYS_close, fd);
    sc2(SYS_chmod, (s32)"/tmp/own/busybox", 0755);
}

static s32 busybox_ok(void) {
    s32 fd = sc3(SYS_open, (s32)"/tmp/own/busybox", 0, 0);
    if (fd < 0) return 0;
    u8 m[4];
    s32 n = sc3(SYS_read, fd, (s32)m, 4);
    sc1(SYS_close, fd);
    return (n == 4 && m[0] == 0x7f && m[1] == 'E' && m[2] == 'L' && m[3] == 'F');
}

static int dec(char *o, int v) {
    char d[12]; int k = 0, i = 0;
    if (v < 0) { o[i++] = '-'; v = -v; }
    if (v == 0) d[k++] = '0';
    while (v) { d[k++] = (char)('0' + (v % 10)); v /= 10; }
    while (k) o[i++] = d[--k];
    return i;
}
static int hexs(char *o, u32 v) {
    const char *hx = "0123456789abcdef";
    int i = 0;
    o[i++] = '0'; o[i++] = 'x';
    for (int k = 7; k >= 0; k--) o[i++] = hx[(v >> (4 * k)) & 15];
    return i;
}
static u32 ns_inode(void) {
    char b[64];
    s32 n = sc3(85 /*readlink*/, (s32)"/proc/self/ns/net", (s32)b, 63);
    if (n <= 0) return 0;
    b[n] = 0;
    u32 v = 0;
    for (s32 i = 0; i < n; i++) {
        if (b[i] >= '0' && b[i] <= '9') v = v * 10 + (u32)(b[i] - '0');
    }
    return v;
}

static void errnote(const char *tag, s32 v) {
    s32 fd = sc3(SYS_open, (s32)"/tmp/own/netshd.err", 0x241, 0644);
    if (fd < 0) return;
    while (*tag) { sc3(SYS_write, fd, (s32)tag, 1); tag++; }
    const char *hx = "0123456789abcdef";
    char h[7];
    h[0] = '0'; h[1] = 'x';
    u32 u = (u32)v;
    h[2] = hx[(u >> 28) & 0xf]; h[3] = hx[(u >> 24) & 0xf];
    h[4] = hx[(u >> 20) & 0xf]; h[5] = hx[(u >> 16) & 0xf];
    h[6] = '\n';
    sc3(SYS_write, fd, (s32)h, 7);
    sc1(SYS_close, fd);
}

static int atoi_(const char *s) {
    int v = 0;
    while (*s >= '0' && *s <= '9') { v = v * 10 + (*s - '0'); s++; }
    return v;
}

static s32 write_all(s32 fd, const u8 *p, s32 n) {
    while (n > 0) {
        s32 r = sc3(SYS_write, fd, (s32)p, n);
        if (r == -4) continue; /* EINTR */
        if (r <= 0) return -1;
        p += r; n -= r;
    }
    return 0;
}

static void build_num_path(char *out, const char *pre, u32 n) {
    int i = 0;
    while (pre[i]) { out[i] = pre[i]; i++; }
    char d[12];
    int k = 0;
    if (n == 0) d[k++] = '0';
    while (n) { d[k++] = (char)('0' + (n % 10)); n /= 10; }
    while (k) out[i++] = d[--k];
    out[i] = 0;
}

/* Allocate a pty.  Returns master fd, stores slave fd in *slave_out. */
static s32 pty_open(s32 *slave_out) {
    const char *mps[5];
    mps[0] = "/tmp/ptsnew/ptmx";
    mps[1] = "/dev/pts/ptmx";
    mps[2] = "/dev/ptmx";
    mps[3] = "/proc/1/root/dev/pts/ptmx";
    mps[4] = 0;

    s32 master = -1;
    for (int i = 0; mps[i]; i++) {
        master = sc3(SYS_open, (s32)mps[i], O_RDWR | O_NOCTTY, 0);
        if (master >= 0) break;
        g_stage = 1; g_err = -master;
        errnote(mps[i], master);
    }
    if (master < 0) {
        /* the outer session may have torn down its mount namespace:
         * recreate /tmp/ptsnew ourselves (we run as root, grsec chroot
         * mount restriction already cleared) and retry */
        sc2(SYS_mkdir, (s32)"/tmp", 0777);
        sc2(SYS_mkdir, (s32)"/tmp/ptsnew", 0777);
        sc5(SYS_mount, (s32)"devpts", (s32)"/tmp/ptsnew", (s32)"devpts",
            0, (s32)"newinstance,ptmxmode=0666");
        master = sc3(SYS_open, (s32)"/tmp/ptsnew/ptmx", O_RDWR | O_NOCTTY, 0);
        if (master < 0) {
            g_stage = 5; g_err = -master;
            errnote("/tmp/ptsnew/ptmx", master);
            return -1;
        }
    }

    s32 unlock = 0, ptn = 0;
    s32 rc = sc3(SYS_ioctl, master, (s32)TIOCSPTLCK, (s32)&unlock);
    if (rc < 0) { g_stage = 2; g_err = -rc; errnote("TIOCSPTLCK ", rc); sc1(SYS_close, master); return -1; }
    rc = sc3(SYS_ioctl, master, (s32)TIOCGPTN, (s32)&ptn);
    if (rc < 0) { g_stage = 3; g_err = -rc; errnote("TIOCGPTN ", rc); sc1(SYS_close, master); return -1; }

    struct winsize ws;
    ws.row = 40; ws.col = 110; ws.xpixel = 0; ws.ypixel = 0;
    sc3(SYS_ioctl, master, (s32)TIOCSWINSZ, (s32)&ws);

    char spath[64];
    s32 slave = -1;
    const char *sps[4];
    sps[0] = "/tmp/ptsnew/";
    sps[1] = "/dev/pts/";
    sps[2] = "/proc/1/root/dev/pts/";
    sps[3] = 0;
    for (int i = 0; sps[i]; i++) {
        build_num_path(spath, sps[i], (u32)ptn);
        slave = sc3(SYS_open, (s32)spath, O_RDWR | O_NOCTTY, 0);
        if (slave >= 0) break;
        g_stage = 4; g_err = -slave;
        errnote(spath, slave);
    }
    if (slave < 0) { sc1(SYS_close, master); return -1; }
    *slave_out = slave;
    return master;
}

static void relay(s32 sock, s32 master) {
    for (;;) {
        struct pollfd pf[2];
        pf[0].fd = sock;   pf[0].events = 1; pf[0].revents = 0;
        pf[1].fd = master; pf[1].events = 1; pf[1].revents = 0;
        s32 r = sc3(SYS_poll, (s32)pf, 2, -1);
        if (r < 0) {
            if (r == -4) continue;
            break;
        }
        if (pf[0].revents & 1) {
            u8 buf[1024];
            s32 n = sc3(SYS_read, sock, (s32)buf, (s32)sizeof(buf));
            if (n <= 0) break;
            if (write_all(master, buf, n) < 0) break;
        }
        if (pf[1].revents & 1) {
            u8 buf[2048];
            s32 n = sc3(SYS_read, master, (s32)buf, (s32)sizeof(buf));
            if (n <= 0) break;
            if (write_all(sock, buf, n) < 0) break;
        }
        if (pf[0].revents & 0x38) break;
        if (pf[1].revents & 0x38) break;
    }
    sc1(SYS_close, master);
    sc1(SYS_close, sock);
}

void main_c(int argc, char **argv) {
    int port = (argc > 1) ? atoi_(argv[1]) : 2324;
    if (port <= 0 || port > 65535) port = 2324;

    sc0(SYS_setsid);
    s32 dn = sc3(SYS_open, (s32)"/dev/null", 2, 0);
    if (dn >= 0) {
        sc2(SYS_dup2, dn, 0);
        sc2(SYS_dup2, dn, 1);
        sc2(SYS_dup2, dn, 2);
        if (dn > 2) sc1(SYS_close, dn);
    }

    g_bb_fd = sc3(SYS_open, (s32)"/tmp/own/busybox", 0, 0);
    errnote("BBFD ", g_bb_fd);
    if (g_bb_fd >= 0) {
        for (;;) {
            s32 n = sc3(SYS_read, g_bb_fd, (s32)(g_bb_store + g_bb_len),
                        (s32)((s32)sizeof(g_bb_store) - g_bb_len));
            if (n <= 0) break;
            g_bb_len += n;
            if (g_bb_len >= (s32)sizeof(g_bb_store)) break;
        }
        sc1(SYS_close, g_bb_fd);
        g_bb_fd = -1;
        errnote("BBLEN ", g_bb_len);
    }

    s32 lfd = sc3(SYS_socket, 2, 1, 0); /* AF_INET, SOCK_STREAM */
    if (lfd < 0) { errnote("SOCKET-FAIL ", lfd); sc1(SYS_exit, 1); }
    int one = 1;
    sc5(294, lfd, 1, 2, (s32)&one, 4); /* setsockopt SO_REUSEADDR */
    u32 sa[4];
    sa[0] = 0x00000002u | ((u32)(((port & 0xff) << 8) | (port >> 8)) << 16);
    sa[1] = 0; sa[2] = 0; sa[3] = 0;
    s32 br = sc3(SYS_bind, lfd, (s32)sa, 16);
    if (br < 0) { errnote("BIND-FAIL ", br); sc1(SYS_exit, 2); }
    s32 lr = sc2(SYS_listen, lfd, 16);
    if (lr < 0) { errnote("LISTEN-FAIL ", lr); sc1(SYS_exit, 3); }
    errnote("LISTEN-OK ", port);

    for (;;) {
        u32 psa[4];
        s32 plen = 16;
        psa[0] = 0; psa[1] = 0; psa[2] = 0; psa[3] = 0;
        s32 cfd = sc3(SYS_accept, lfd, (s32)psa, (s32)&plen);
        if (cfd < 0) continue;

        if (!busybox_ok()) materialize_busybox();

        s32 slave = -1;
        s32 master = pty_open(&slave);
        if (master < 0) {
            char m[192];
            int i = 0;
            const char *p = "netshd: no pty stage=";
            while (*p) m[i++] = *p++;
            i += dec(m + i, g_stage);
            p = " err="; while (*p) m[i++] = *p++;
            i += dec(m + i, g_err);
            p = " ns="; while (*p) m[i++] = *p++;
            i += hexs(m + i, ns_inode());
            p = " pid="; while (*p) m[i++] = *p++;
            i += dec(m + i, sc0(20 /*getpid*/));
            p = " peer="; while (*p) m[i++] = *p++;
            i += hexs(m + i, psa[1]);
            m[i++] = ':';
            i += dec(m + i, (int)(((psa[0] >> 8) & 0xff) | ((psa[0] & 0xff) << 8)));
            p = " root="; while (*p) m[i++] = *p++;
            {
                char rb[64];
                s32 rn = sc3(85 /*readlink*/, (s32)"/proc/self/root", (s32)rb, 63);
                if (rn > 0) for (s32 k = 0; k < rn && i < 180; k++) m[i++] = rb[k];
                else m[i++] = '?';
            }
            m[i++] = '\r'; m[i++] = '\n';
            write_all(cfd, (const u8 *)m, i);
            sc1(SYS_close, cfd);
            continue;
        }

        s32 pid = sc0(SYS_fork);
        if (pid == 0) {
            /* child: ash on the pty slave */
            sc1(SYS_close, lfd);
            sc1(SYS_close, cfd);
            sc1(SYS_close, master);
            sc0(SYS_setsid);
            sc3(SYS_ioctl, slave, (s32)TIOCSCTTY, 0);
            sc2(SYS_dup2, slave, 0);
            sc2(SYS_dup2, slave, 1);
            sc2(SYS_dup2, slave, 2);
            if (slave > 2) sc1(SYS_close, slave);
            char *av[3];
            av[0] = (char *)"sh";
            av[1] = (char *)"-i";
            av[2] = 0;
            char *ev[7];
            ev[0] = (char *)"PATH=/tmp/own/bin:/tmp/own:/bin:/usr/bin:/sbin:/usr/sbin";
            ev[1] = (char *)"HOME=/tmp/own";
            ev[2] = (char *)"TERM=xterm-256color";
            ev[3] = (char *)"PS1=roku-root# ";
            ev[4] = (char *)"USER=root";
            ev[5] = (char *)"ENV=";
            ev[6] = 0;
            s32 er = sc3(SYS_execve, (s32)"/tmp/own/busybox", (s32)av, (s32)ev);
            s32 er1 = er;
            char *av2[3];
            av2[0] = (char *)"sh"; av2[1] = (char *)"-i"; av2[2] = 0;
            s32 er2 = sc3(SYS_execve, (s32)"/bin/sh", (s32)av2, (s32)ev);
            char m[200];
            int mi = 0;
            const char *p = "netshd: exec failed err=";
            while (*p) m[mi++] = *p++;
            mi += dec(m + mi, -er1);
            p = " sh="; while (*p) m[mi++] = *p++;
            mi += dec(m + mi, -er2);
            p = " mat="; while (*p) m[mi++] = *p++;
            mi += dec(m + mi, g_mat_n);
            m[mi++] = '/'; mi += dec(m + mi, g_mat_er);
            p = " cache="; while (*p) m[mi++] = *p++;
            mi += dec(m + mi, g_bb_len);
            p = " bbfd="; while (*p) m[mi++] = *p++;
            mi += dec(m + mi, g_bb_fd);
            p = " bbsz="; while (*p) m[mi++] = *p++;
            {
                s32 tf = sc3(SYS_open, (s32)"/tmp/own/busybox", 0, 0);
                s32 sz = -1;
                if (tf >= 0) {
                    sz = sc3(19 /*lseek*/, tf, 0, 2 /*SEEK_END*/);
                    sc1(SYS_close, tf);
                }
                mi += dec(m + mi, sz);
            }
            p = " bboval="; while (*p) m[mi++] = *p++;
            {
                s32 tf = sc3(SYS_open, (s32)"/tmp/own", 0, 0);
                mi += dec(m + mi, tf);
                if (tf >= 0) sc1(SYS_close, tf);
            }
            m[mi++] = '\r'; m[mi++] = '\n';
            sc3(SYS_write, 2, (s32)m, mi);
            sc1(SYS_exit_group, 1);
        }
        sc1(SYS_close, slave);
        if (pid < 0) {
            errnote("FORK-FAIL ", pid);
            sc1(SYS_close, master);
            sc1(SYS_close, cfd);
            continue;
        }
        /* parent: relay this connection */
        relay(cfd, master);
    }
}

__attribute__((naked, noreturn)) void _start(void) {
    __asm__ volatile(
        "ldr r0, [sp]\n\t"
        "add r1, sp, #4\n\t"
        "bl main_c\n\t"
        "mov r7, #1\n\t"
        "svc #0\n\t");
}
