/* net_ws.h - WebSocket client codec (RFC 6455) for the N: device's WS: and
 * WSS: schemes.
 *
 * The opening handshake and the framing, as a pure stateful byte filter: no
 * I/O, no lwIP and no clock, so it is host-testable with byte vectors, like
 * net_telnet.  The net service feeds received TCP bytes in, sends what the
 * codec builds, and answers the pings and closes it reports.
 *
 * What comes out of ws_feed is the server's DATA frames only (text, binary,
 * continuation), each still carrying its own wire header.  Keeping the header
 * is what preserves message boundaries in the handle's byte ring, and it means
 * the output is never more than WS_HDR_MAX bytes longer than the input, which
 * is what the service's drop-free back-pressure relies on.  A header is only
 * ever emitted whole.
 *
 * Not done: extensions (so no compression), and checking that text is UTF-8.
 */
#ifndef NET_WS_H
#define NET_WS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define WS_PORT        80u
#define WSS_PORT       443u

/* opcodes */
#define WS_OP_CONT     0x0u
#define WS_OP_TEXT     0x1u
#define WS_OP_BINARY   0x2u
#define WS_OP_CLOSE    0x8u
#define WS_OP_PING     0x9u
#define WS_OP_PONG     0xAu

/* close codes */
#define WS_CLOSE_NORMAL     1000u
#define WS_CLOSE_PROTOCOL   1002u
#define WS_CLOSE_NONE       1005u /* the server's Close frame gave no code     */
#define WS_CLOSE_ABNORMAL   1006u /* the connection ended without a Close      */

#define WS_HDR_MAX     10u    /* longest header of an unmasked frame           */
#define WS_TX_HDR_MAX  14u    /* the same with the client's mask               */
#define WS_CTL_MAX     125u   /* longest control frame payload                 */
#define WS_KEY_LEN     24u    /* Sec-WebSocket-Key, characters                 */
#define WS_ACCEPT_LEN  28u    /* Sec-WebSocket-Accept, characters              */

typedef struct {
   /* opening handshake */
   char     accept[WS_ACCEPT_LEN + 1u];  /* the answer our key must get        */
   bool     open;             /* the server's 101 has been read and checked    */
   uint16_t http_code;        /* its status code, 0 until the first line is in */
   uint8_t  seen;             /* which required headers have arrived           */
   uint16_t head_len;         /* header bytes so far, to bound them            */
   uint8_t  line_len;
   char     line[128];        /* a longer line is cut: none of ours are        */
   /* frames */
   uint8_t  hdr[WS_HDR_MAX];  /* the frame header being collected              */
   uint8_t  hdr_len;
   bool     in_payload;       /* hdr is complete, `left` bytes to come         */
   uint32_t left;
   bool     in_message;       /* a fragmented message is unfinished            */
   uint8_t  ctl[WS_CTL_MAX];  /* the control frame being collected             */
   uint8_t  ctl_len;
   /* for the caller to act on */
   bool     failed;           /* protocol error: nothing more will be decoded  */
   bool     closed;           /* a Close frame arrived: likewise               */
   uint16_t close_code;       /* its code, or WS_CLOSE_NONE                    */
   bool     pong_due;         /* a ping wants answering with pong[0..pong_len) */
   uint8_t  pong_len;
   uint8_t  pong[WS_CTL_MAX];
} ws_ctx_t;

/* Start a connection: make the Sec-WebSocket-Key from 16 random bytes and
   remember the answer it must get. */
void ws_start(ws_ctx_t *ws, const uint8_t random[16], char key[WS_KEY_LEN + 1u]);

/* Build the request up to, not including, the blank line that ends it, so the
   caller can add headers.  0 if it does not fit. */
size_t ws_build_request(char *out, size_t out_sz, const char *host, uint16_t port,
                        bool tls, const char *path, const char *key);

/* hdr[0..len) is a run of "Name: value" lines that may go into the request:
   printable text, each line ended by CR LF, with no blank line. */
bool ws_headers_ok(const char *hdr, size_t len);

/* Decode received bytes.  out must hold len + WS_HDR_MAX bytes; returns how
   many were written.  Check failed, closed and pong_due afterwards. */
size_t ws_feed(ws_ctx_t *ws, const uint8_t *in, size_t len, uint8_t *out);

/* The length of the frame header that starts with byte b1 at offset 1 (2, 4 or
   10), and the payload length it gives, for reading ws_feed's output back. */
size_t   ws_header_size(uint8_t b1);
uint32_t ws_header_payload(const uint8_t *hdr);

/* Header of an unfragmented client frame; returns its length. */
size_t ws_build_header(uint8_t out[WS_TX_HDR_MAX], uint8_t op, uint32_t len,
                       const uint8_t mask[4]);
/* dst = src masked, where src[0] is byte `pos` of the payload. */
void ws_mask(uint8_t *dst, const uint8_t *src, size_t len, const uint8_t mask[4],
             uint32_t pos);
/* A whole client control frame (len <= WS_CTL_MAX); returns its length. */
size_t ws_build_control(uint8_t out[6u + WS_CTL_MAX], uint8_t op,
                        const uint8_t *payload, uint8_t len, const uint8_t mask[4]);

#endif /* NET_WS_H */
