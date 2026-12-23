#ifndef NET_SERVICE_H
#define NET_SERVICE_H

/*
  The IP/net service - Berkeley-ish TCP/UDP sockets on the &FCA6 services
  port (command range SERVICE_CMD_NET_FIRST..LAST in services.h).

  Shape follows the FAT and AUN services exactly: a page-aligned command
  block lives in the JIM buffer; the command-register low nibble selects a
  handle (0..NET_MAX_HANDLES-1, like a FAT file handle); the result byte is
  read back from the command register.  The FRED write handler runs in FIQ
  and only *latches* the request - all lwIP work happens on the main loop in
  net_poll(), never in FIQ (the cardinal rule: see the AUN service and
  never-error-to-a-mounted-ADFS).  Async operations return NET_PENDING (bit 7
  set); the Beeb re-issues the same command to poll for completion, exactly
  like the AUN TX/TX_POLL and FAT idioms.

  Implemented here: raw TCP/UDP sockets + DNS + listen/accept (45-57), and the
  N: device verbs (60-64) with TCP/HTTP/UDP/TNFS/TELNET/WS adapters, and the
  WebSocket verbs (66-68).

  ---- Command block layout (offsets from the page-aligned command pointer,
       multi-byte fields little-endian) --------------------------------------

    [0]        command number (NET_CMD_*)
    handle   = command-register low nibble (data & 0x0F)

    open  (45)  in : [1] type (NET_TYPE_TCP / NET_TYPE_UDP)
    dns   (46)  in : [1..] hostname, NUL-terminated
                out: [4..7] resolved IPv4 (network order: [4]=first octet)
    connect(47) in : [1..4] IPv4 (as dns out), [5..6] port
    send  (50)  in : [1..3] length, [4..7] JIM source offset (from DISC_RAM_BASE)
                out: [1..3] bytes actually queued
    recv  (51)  in : [1..3] max length, [4..7] JIM dest offset
                out: [1..3] bytes actually read (0 = none yet; result NET_EOF
                     once the peer closed and the ring has drained)
    recv_avail(52) out: [1..3] bytes waiting in the RX ring
    bind  (48)  in : [1..2] local port (UDP: bind now; TCP: kept for listen)
    listen(49)  -  first call opens the listener (NET_PENDING); each later
                   call yields the next accepted connection's handle in [1]
                   (NET_OK), or NET_PENDING while none is waiting
    udp_sendto(55) in : [1..4] IPv4, [5..6] port, [7..9] length,
                        [10..13] JIM source offset;  out: [7..9] length sent
    udp_recvfrom(56) in : [7..9] max length, [10..13] JIM dest offset
                     out: [1..4] peer IPv4, [5..6] peer port, [7..9] length
                          (0 = nothing waiting)
    close (53)  -  graceful close (NET_PENDING until FIN/timeout)
    status(54)  out: [1] state (net_state_t), [2] flags (NET_FLAG_*),
                     [3..6] remote IPv4, [7..8] remote port,
                     [9..11] bytes waiting in the RX ring

    WebSocket: url_open (60) a WS:// or WSS:// URL, then
    ws_recv(66) in : [1..3] max length, [4..7] JIM dest offset
                out: [1..3] bytes read, [8] message type (NET_WS_TEXT /
                     NET_WS_BINARY, or NET_WS_NONE: nothing waiting),
                     [9] flags (NET_WS_MORE: this message is not finished -
                     ask again, even after 0 bytes), and with NET_EOF
                     [10..11] the server's close code
                Never returns bytes of two messages at once.
    ws_send(67) in : [1..3] length, [4..7] JIM source offset, [8] type
                One whole message.  NET_PENDING until all of it is queued:
                re-issue it unchanged, leaving the source alone.
    ws_headers(68) in : [1..3] length, [4..7] JIM source offset
                Extra "Name: value" CR LF lines for this handle's next
                WebSocket open.  Used once; close (53/63) drops them.
    url_read, url_write, url_status and url_close work too: read runs the
    messages together, write sends one text message, close says goodbye first.

  Every result is a single byte read back from the command register:
    0x00        OK
    0x80        NET_BUSY - the command is latched but the poll has not run
                yet; spin (the FAT-service "BMI wait" idiom), clears in one
                poll pass
    0x01        NET_PENDING - async op still in progress; RE-ISSUE the command
                to poll again (bit-7-clear so the spin exits first)
    0x20        NET_EOF
    0x21..0x3F  NET_ERR_* errors
  The error range is kept clear of the FatFs FR_* codes (0..20) and the AUN
  codes (0..7) so a mixed-service Beeb error handler can tell the families
  apart.
*/

#include <stdbool.h>
#include <stdint.h>

/* Emulator-table init: instance = nIRQ source id, address = services base. */
void net_service_init(uint8_t instance, uint8_t address);

/* ---- async network utilities (firmware-internal, not a Beeb ABI) --------
   ICMP echo and SNTP for whichever Beeb-facing service wants to offer them:
   the mechanism is IP, so it lives with lwIP rather than in a ROM service.
   One of each may be in flight - the host is synchronous - so there is no
   handle.  Start one, then poll it until it leaves NET_UTIL_BUSY; poll
   reports a terminal state once and returns to NET_UTIL_IDLE, releasing the
   PCB, so the caller starts the next request when it next sees IDLE. */
typedef enum {
   NET_UTIL_IDLE = 0,   /* nothing in flight                                 */
   NET_UTIL_BUSY,       /* resolving, or waiting for the reply               */
   NET_UTIL_DONE,       /* result written to the out parameter               */
   NET_UTIL_TIMEOUT,    /* no reply inside the deadline                      */
   NET_UTIL_FAILED      /* DNS said no, or lwIP refused to send              */
} net_util_state_t;

bool net_ping_start(const char *host);              /* false: could not start */
net_util_state_t net_ping_poll(uint32_t *elapsed_ms);
void net_ping_cancel(void);

/* The SNTP server to ask: `configured` (the config key) if set and not empty,
   else the NTP server of the current DHCP lease (option 42), else
   NET_NTP_DEFAULT_SERVER.  The result is valid until the lease changes. */
#define NET_NTP_DEFAULT_SERVER "pool.ntp.org"
typedef enum {
   NET_NTP_FROM_CONFIG,      /* the config key                     */
   NET_NTP_FROM_DHCP,        /* DHCP option 42 of the current lease */
   NET_NTP_FROM_DEFAULT      /* NET_NTP_DEFAULT_SERVER              */
} net_ntp_source_t;
net_ntp_source_t net_ntp_server_source(const char *configured);
const char *net_ntp_server(const char *configured);

bool net_time_start(const char *server);
net_util_state_t net_time_poll(uint32_t *ntp_seconds);
void net_time_cancel(void);

/* ---- ABI constants (shared with the Beeb-side client and the tests) ----- */

/* Command numbers (must lie within SERVICE_CMD_NET_FIRST..LAST). */
#define NET_CMD_OPEN         45u
#define NET_CMD_DNS          46u
#define NET_CMD_CONNECT      47u
#define NET_CMD_BIND         48u   /* set local port (UDP bind / TCP listen) */
#define NET_CMD_LISTEN       49u   /* accept inbound TCP on the bound port    */
#define NET_CMD_SEND         50u
#define NET_CMD_RECV         51u
#define NET_CMD_RECV_AVAIL   52u
#define NET_CMD_CLOSE        53u
#define NET_CMD_STATUS       54u
#define NET_CMD_UDP_SENDTO   55u
#define NET_CMD_UDP_RECVFROM 56u
#define NET_CMD_IRQ          57u   /* [1] NET_IRQ_*                           */
#define NET_IRQ_OFF          0u    /* neither of these (default)              */
#define NET_IRQ_LEVEL        1u    /* nIRQ is held while ANY handle has unread data */
#define NET_IRQ_EVENTS       2u    /* nIRQ for each event on THIS handle, until it
                                      closes: see the event registers         */
#define NET_CMD_COPY_PUBLIC  58u   /* internal: scratch -> public 64K JIM     */
/* Layer 2 - the N: device: open a URL like a file (Stage 2). */
#define NET_CMD_URL_OPEN     60u   /* in [2..] URL (0-term); scheme picks adapter */
#define NET_CMD_URL_READ     61u   /* like recv, on the URL's stream              */
#define NET_CMD_URL_WRITE    62u   /* like send                                   */
#define NET_CMD_URL_CLOSE    63u
#define NET_CMD_URL_STATUS   64u   /* [1..4] DVSTAT {waiting_lo,hi,connected,error},
                                      [5] state, [6] flags, [7..8] HTTP code       */
/* WebSocket messages, on a handle opened with a WS:// or WSS:// URL. */
#define NET_CMD_WS_RECV      66u
#define NET_CMD_WS_SEND      67u
#define NET_CMD_WS_HEADERS   68u

/* The event registers, in FRED at net_addr (&FC18 as shipped).  An interrupt
   handler cannot use the services port, because the program it interrupted may
   be part way through using it.  These it can.

   An event means that the network changed something on a handle, so that a
   command on it has something new to say: data, a finished or failed open, a
   lookup, a connection to accept, a close, or room to send more after a send
   that could not take everything.  It does not say which.

   Bit N is handle N.  An event sets it in PENDING, for the program, and, after
   NET_IRQ_EVENTS on that handle, in IRQ, for the interrupt handler.  nIRQ is
   low while IRQ is not 0.  Writing a register clears the bits written as 1, so
   writing back what was read cannot lose an event.  Clear PENDING before
   reading the handle, not after, and read until nothing is waiting.
   If nothing clears IRQ for a second, it clears itself and those handles stop
   interrupting, as if by NET_IRQ_OFF: otherwise a missing handler would stop the
   Beeb for good.

   The next four say what happened, for the same handles and cleared the same
   way.  A handle gets one of OPENED and FAILED, for each open; MESSAGE whenever
   there is something to read; and CLOSED once, when an open connection ends for
   any reason.  MESSAGE waits for a whole WebSocket message.  It comes back after
   a read that leaves another waiting, without an interrupt, and goes when nothing
   is left.  So a program can read one message each time MESSAGE is set, clearing
   it first, and will see each message once.

   With NET_IRQ_EVENTS, a URL open that answers NET_PENDING carries on by itself
   until OPENED or FAILED: there is no need to re-issue it. */
#define NET_EV_PENDING       0u
#define NET_EV_IRQ           1u
#define NET_EV_ID            2u    /* reads NET_EV_ID_VALUE: they are there   */
#define NET_EV_ID_VALUE      0xA9u
#define NET_EV_OPENED        3u
#define NET_EV_MESSAGE       4u
#define NET_EV_CLOSED        5u
#define NET_EV_FAILED        6u
#define NET_EV_REGISTERS     7u

/* Socket type (open [1]). */
#define NET_TYPE_TCP         0u
#define NET_TYPE_UDP         1u

/* URL adapter (chosen from the scheme by net_url_open). */
#define NET_URL_TCP          0u
#define NET_URL_UDP          1u
#define NET_URL_HTTP         2u
#define NET_URL_TNFS         3u
#define NET_URL_TELNET       4u
#define NET_URL_WS           5u

/* ws_recv / ws_send message type ([8]) and ws_recv flags ([9]). */
#define NET_WS_TEXT          1u
#define NET_WS_BINARY        2u
#define NET_WS_NONE          0xFFu
#define NET_WS_MORE          0x01u
#define NET_WS_HEADERS_MAX   1024u /* ws_headers: longest set of lines      */

/* url_open open-mode byte ([1]) - FujiNet aux1 encoding (network_open) */
#define NET_OPEN_READ        4u    /* read-only  (0 also treated as read)  */
#define NET_OPEN_WRITE       8u    /* write / create / truncate            */
#define NET_OPEN_RW          12u   /* read-write / create                  */
#define NET_OPEN_DIR         13u   /* directory (also: a trailing '/' path) */

/* Result byte. */
#define NET_OK               0x00u
#define NET_EOF              0x20u /* peer closed and the RX ring is drained */
#define NET_ERR_INUSE        0x21u /* handle already open                    */
#define NET_ERR_NOTOPEN      0x22u /* handle not open / wrong type           */
#define NET_ERR_PARAM        0x23u /* bad JIM offset/length or arguments     */
#define NET_ERR_DNS          0x24u /* name resolution failed                 */
#define NET_ERR_CONN         0x25u /* refused / reset / unreachable          */
#define NET_ERR_NOMEM        0x26u /* out of pcbs / heap                     */
#define NET_ERR_UNSUPPORTED  0x27u /* command not implemented (yet)          */
#define NET_ERR_DISABLED     0x28u /* net_enable=0 in Pi1MHz.cfg             */
#define NET_ERR_TCP_ROUTE    0x2Au /* lwIP could not route the TCP connection */
#define NET_ERR_TCP_TIMEOUT  0x2Bu /* TCP handshake or stream timed out       */
#define NET_ERR_TCP_RESET    0x2Cu /* peer reset the TCP connection            */
#define NET_ERR_TCP_ABORT    0x2Du /* local TCP stack aborted the connection    */
#define NET_ERR_TCP_CLOSED   0x2Eu /* connection closed unexpectedly            */
#define NET_ERR_TCP_IF       0x2Fu /* network interface rejected the operation  */
#define NET_ERR_HTTP_STATUS  0x30u /* HTTP response was not successful          */
#define NET_ERR_TLS          0x31u /* https: no CA bundle, or the server's certificate did not verify */
#define NET_ERR_WS           0x32u /* the peer broke the WebSocket protocol     */
/* NET_PENDING is bit-7-CLEAR on purpose.  Bit 7 set means "the command was
   latched in FIQ but the main-loop poll has not produced a result yet" - the
   Beeb spins on it (the FAT-service "BMI wait" idiom) and it clears within one
   poll pass.  An async operation (connect/dns/close) that is still in progress
   must therefore report a bit-7-CLEAR code so the spin exits; the Beeb then
   RE-ISSUES the command to poll again.  A busy-spin that never cleared would
   deadlock, since the Pi only re-evaluates on a fresh dispatch. */
#define NET_PENDING          0x01u /* async in progress: re-issue the command */
#define NET_BUSY             0x80u /* transient: poll has not run yet (spin)  */

/* status [1] - handle state. */
typedef enum {
   NET_ST_FREE       = 0u,
   NET_ST_IDLE       = 1u,   /* open, not connected                         */
   NET_ST_RESOLVING  = 2u,
   NET_ST_CONNECTING = 3u,
   NET_ST_CONNECTED  = 4u,
   NET_ST_LISTENING  = 5u,
   NET_ST_CLOSING    = 6u,
   NET_ST_ERROR      = 7u
} net_state_t;

/* status [2] - flag bits. */
#define NET_FLAG_CONNECTED   0x01u
#define NET_FLAG_RX_EOF      0x02u /* peer sent FIN                          */
#define NET_FLAG_ERROR       0x04u
#define NET_FLAG_RX_READY    0x08u /* bytes waiting in the RX ring           */

/* Handles 0..NET_BEEB_HANDLES-1 are the Beeb's (its command page picks one);
   the rest belong to Pi-side clients through net_capi_* below, so neither
   side can take the other's.  All of them < MEMP_NUM_TCP_PCB (16). */
#define NET_BEEB_HANDLES     8u
#define NET_CAPI_HANDLES     5u    /* the FujiNet device: fn-rom's 5 channels */
#define NET_MODEM_HANDLES    1u    /* the serial modem's line, its own so a
                                      busy FujiNet can never take it */
#define NET_MAX_HANDLES      (NET_BEEB_HANDLES + NET_CAPI_HANDLES + NET_MODEM_HANDLES)
#define NET_RX_RING_SIZE     8192u /* per-handle byte-stream ring            */
/* One shared ring, claimed by whichever handle meets a chain too large for its
   own.  lwIP re-presents a whole chain rather than a prefix, so a chain bigger
   than the ring can never fit however much the host drains - it would park for
   ever.  TCP_WND is 44*TCP_MSS = 64,240, so 65536 accepts any single chain.
   Sized once and shared because nothing requires two such chains at once. */
#define NET_RX_RING_LARGE   65536u /* shared, claimed on demand              */

/* ---- URL sessions for Pi-side clients ------------------------------------
   The N: device's URL verbs as C calls, on handles NET_BEEB_HANDLES.. .
   Everything runs on the main loop and nothing waits: an open or a read
   that cannot finish yet answers NET_PENDING / zero bytes and is simply
   called again later, as the Beeb's commands are. */

/* HTTP methods (the FujiNet NetworkDevice codes). */
#define NET_HTTP_GET         1u
#define NET_HTTP_POST        2u
#define NET_HTTP_PUT         3u
#define NET_HTTP_DELETE      4u
#define NET_HTTP_HEAD        5u

typedef struct {
   uint8_t     method;        /* NET_HTTP_*; 0 means GET              */
   uint32_t    body_len;      /* Content-Length of a POST/PUT body    */
   const char *content_type;  /* request Content-Type, or NULL        */
} net_http_opts_t;

int      net_capi_alloc(void);             /* a free handle, or -1 */
int      net_capi_alloc_modem(void);       /* the modem's handle, or -1 if taken */
/* Advance the open; NET_OK once ready, NET_PENDING while under way, or an
   error.  url/opts must be the same on every call for one open. */
uint8_t  net_capi_open(int h, const char *url, uint8_t mode, const net_http_opts_t *opts);
/* NET_OK (with *got, possibly 0: nothing yet), NET_EOF, or an error. */
uint8_t  net_capi_read(int h, uint8_t *dst, uint32_t max, uint32_t *got);
/* NET_OK with *done (possibly 0: the send buffer is full, try again). */
uint8_t  net_capi_write(int h, const uint8_t *src, uint32_t len, uint32_t *done);
void     net_capi_close(int h);
uint16_t net_capi_http_code(int h);         /* 0 until the headers are in */
bool     net_capi_enabled(void);            /* net_enable=1 */

#endif /* NET_SERVICE_H */
