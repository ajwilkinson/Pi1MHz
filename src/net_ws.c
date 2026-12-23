/* net_ws.c - see net_ws.h. */
#include "net_ws.h"

#include <stdio.h>
#include <string.h>
#include <strings.h>

/* A response head longer than this is not a WebSocket server's. */
#define WS_HEAD_MAX    16384u

/* ws_ctx_t.seen */
#define SEEN_UPGRADE     0x01u
#define SEEN_CONNECTION  0x02u
#define SEEN_ACCEPT      0x04u
#define SEEN_ALL         0x07u

/* ---- SHA-1 and Base64, for the handshake only ---------------------------- */

static uint32_t rol(uint32_t v, unsigned int n) { return (v << n) | (v >> (32u - n)); }

static void sha1_block(uint32_t h[5], const uint8_t *p)
{
   uint32_t w[80];
   uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
   for (unsigned int i = 0; i < 16u; i++)
      w[i] = ((uint32_t)p[4u * i] << 24) | ((uint32_t)p[4u * i + 1u] << 16)
           | ((uint32_t)p[4u * i + 2u] << 8) | p[4u * i + 3u];
   for (unsigned int i = 16u; i < 80u; i++)
      w[i] = rol(w[i - 3u] ^ w[i - 8u] ^ w[i - 14u] ^ w[i - 16u], 1u);
   for (unsigned int i = 0; i < 80u; i++) {
      uint32_t f, k, t;
      if      (i < 20u) { f = (b & c) | (~b & d);          k = 0x5A827999u; }
      else if (i < 40u) { f = b ^ c ^ d;                   k = 0x6ED9EBA1u; }
      else if (i < 60u) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDCu; }
      else              { f = b ^ c ^ d;                   k = 0xCA62C1D6u; }
      t = rol(a, 5u) + f + e + k + w[i];
      e = d; d = c; c = rol(b, 30u); b = a; a = t;
   }
   h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e;
}

/* SHA-1 of a message of 56 to 119 bytes, which always pads to two blocks: the
   handshake's is 60. */
static void sha1_two_blocks(const uint8_t *msg, size_t len, uint8_t digest[20])
{
   uint32_t h[5] = { 0x67452301u, 0xEFCDAB89u, 0x98BADCFEu, 0x10325476u, 0xC3D2E1F0u };
   uint8_t  buf[128] = { 0 };
   memcpy(buf, msg, len);
   buf[len] = 0x80u;
   buf[126] = (uint8_t)((len * 8u) >> 8);
   buf[127] = (uint8_t)(len * 8u);
   sha1_block(h, buf);
   sha1_block(h, buf + 64);
   for (unsigned int i = 0; i < 20u; i++)
      digest[i] = (uint8_t)(h[i / 4u] >> (24u - 8u * (i % 4u)));
}

static void base64(const uint8_t *in, size_t len, char *out)
{
   static const char set[] =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
   while (len != 0u) {
      size_t   n = (len < 3u) ? len : 3u;
      uint32_t v = (uint32_t)in[0] << 16;
      if (n > 1u) v |= (uint32_t)in[1] << 8;
      if (n > 2u) v |= in[2];
      *out++ = set[(v >> 18) & 63u];
      *out++ = set[(v >> 12) & 63u];
      *out++ = (n > 1u) ? set[(v >> 6) & 63u] : '=';
      *out++ = (n > 2u) ? set[v & 63u] : '=';
      in += n;
      len -= n;
   }
   *out = '\0';
}

/* ---- opening handshake --------------------------------------------------- */

void ws_start(ws_ctx_t *ws, const uint8_t random[16], char key[WS_KEY_LEN + 1u])
{
   static const char guid[] = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
   uint8_t msg[WS_KEY_LEN + sizeof guid - 1u];
   uint8_t digest[20];

   memset(ws, 0, sizeof *ws);
   base64(random, 16u, key);
   memcpy(msg, key, WS_KEY_LEN);
   memcpy(msg + WS_KEY_LEN, guid, sizeof guid - 1u);
   sha1_two_blocks(msg, sizeof msg, digest);
   base64(digest, sizeof digest, ws->accept);
}

size_t ws_build_request(char *out, size_t out_sz, const char *host, uint16_t port,
                        bool tls, const char *path, const char *key)
{
   char portstr[8] = "";
   int  n;
   if (port != (tls ? WSS_PORT : WS_PORT))
      snprintf(portstr, sizeof portstr, ":%u", (unsigned int)port);
   n = snprintf(out, out_sz,
                "GET %s HTTP/1.1\r\nHost: %s%s\r\n"
                "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n",
                path, host, portstr, key);
   return (n < 0 || (size_t)n >= out_sz) ? 0u : (size_t)n;
}

bool ws_headers_ok(const char *hdr, size_t len)
{
   size_t start = 0u;
   for (size_t i = 0; i < len; i++) {
      unsigned char c = (unsigned char)hdr[i];
      if (c == '\r') {
         const char *colon = memchr(hdr + start, ':', i - start);
         if (colon == NULL || colon == hdr + start || i + 1u >= len || hdr[i + 1u] != '\n')
            return false;
         i++;
         start = i + 1u;
      } else if ((c < 0x20u && c != '\t') || c == 0x7Fu)
         return false;
   }
   return start == len;              /* the last line was ended */
}

/* If line is the header `name` (given with its colon), its value; else NULL. */
static const char *header_value(const char *line, const char *name)
{
   size_t n = strlen(name);
   if (strncasecmp(line, name, n) != 0)
      return NULL;
   line += n;
   while (*line == ' ' || *line == '\t')
      line++;
   return line;
}

/* The comma-separated list s has the element want, ignoring case. */
static bool list_has(const char *s, const char *want)
{
   size_t n = strlen(want);
   while (*s != '\0') {
      size_t len;
      s += strspn(s, " \t,");
      len = strcspn(s, " \t,");
      if (len == n && strncasecmp(s, want, n) == 0)
         return true;
      s += len;
   }
   return false;
}

/* One complete line of the response head, NUL-terminated, without its CR LF. */
static void handshake_line(ws_ctx_t *ws)
{
   const char *line = ws->line;
   const char *v;

   if (ws->http_code == 0u) {        /* "HTTP/1.1 101 Switching Protocols" */
      if (strncmp(line, "HTTP/1.", 7) != 0 || line[7] == '\0' || line[8] != ' ') {
         ws->failed = true;
         return;
      }
      unsigned int code = 0u;
      for (unsigned int i = 9u; i < 12u; i++) {
         if (line[i] < '0' || line[i] > '9') { ws->failed = true; return; }
         code = code * 10u + (unsigned int)(line[i] - '0');
      }
      ws->http_code = (uint16_t)code;
      if (ws->http_code != 101u)     /* refused, or a redirect */
         ws->failed = true;
      return;
   }
   if (line[0] == '\0') {            /* end of the head */
      if (ws->seen == SEEN_ALL)
         ws->open = true;
      else
         ws->failed = true;
      return;
   }
   if ((v = header_value(line, "Upgrade:")) != NULL) {
      if (list_has(v, "websocket")) ws->seen |= SEEN_UPGRADE;
   } else if ((v = header_value(line, "Connection:")) != NULL) {
      if (list_has(v, "upgrade")) ws->seen |= SEEN_CONNECTION;
   } else if ((v = header_value(line, "Sec-WebSocket-Accept:")) != NULL) {
      if (strncmp(v, ws->accept, WS_ACCEPT_LEN) == 0
          && v[WS_ACCEPT_LEN + strspn(v + WS_ACCEPT_LEN, " \t")] == '\0')
         ws->seen |= SEEN_ACCEPT;
      else
         ws->failed = true;
   } else if (header_value(line, "Sec-WebSocket-Extensions:") != NULL)
      ws->failed = true;             /* we offered none, so could not decode it */
}

/* Consume response head bytes; returns how many (all, unless the head ended or
   failed part way). */
static size_t feed_handshake(ws_ctx_t *ws, const uint8_t *in, size_t len)
{
   size_t i = 0u;
   while (i < len && !ws->open && !ws->failed) {
      uint8_t c = in[i++];
      if (++ws->head_len > WS_HEAD_MAX) {
         ws->failed = true;
      } else if (c == '\n') {
         if (ws->line_len != 0u && ws->line[ws->line_len - 1u] == '\r')
            ws->line_len--;
         ws->line[ws->line_len] = '\0';
         ws->line_len = 0u;
         handshake_line(ws);
      } else if (ws->line_len < sizeof ws->line - 1u)
         ws->line[ws->line_len++] = (char)c;
   }
   return i;
}

/* ---- frames from the server ---------------------------------------------- */

size_t ws_header_size(uint8_t b1)
{
   uint8_t n = b1 & 0x7Fu;
   return (n == 126u) ? 4u : (n == 127u) ? WS_HDR_MAX : 2u;
}

uint32_t ws_header_payload(const uint8_t *hdr)
{
   uint8_t n = hdr[1] & 0x7Fu;
   if (n == 126u)
      return ((uint32_t)hdr[2] << 8) | hdr[3];
   if (n == 127u)                    /* ws_feed refuses anything over 32 bits */
      return ((uint32_t)hdr[6] << 24) | ((uint32_t)hdr[7] << 16)
           | ((uint32_t)hdr[8] << 8) | hdr[9];
   return n;
}

/* ws->hdr is complete: is it a frame a server may send now? */
static bool header_ok(const ws_ctx_t *ws)
{
   uint8_t op  = ws->hdr[0] & 0x0Fu;
   bool    fin = (ws->hdr[0] & 0x80u) != 0u;
   if ((ws->hdr[0] & 0x70u) != 0u || (ws->hdr[1] & 0x80u) != 0u)
      return false;                  /* an extension, or masked */
   if (op >= WS_OP_CLOSE)
      return op <= WS_OP_PONG && fin && (ws->hdr[1] & 0x7Fu) <= WS_CTL_MAX;
   if (op > WS_OP_BINARY || (op == WS_OP_CONT) != ws->in_message)
      return false;
   return (ws->hdr[1] & 0x7Fu) != 127u
          || (ws->hdr[2] | ws->hdr[3] | ws->hdr[4] | ws->hdr[5]) == 0u;
}

static void control_frame(ws_ctx_t *ws, uint8_t op)
{
   if (op == WS_OP_PING) {           /* only the latest ping needs an answer */
      memcpy(ws->pong, ws->ctl, ws->ctl_len);
      ws->pong_len = ws->ctl_len;
      ws->pong_due = true;
   } else if (op == WS_OP_CLOSE) {
      if (ws->ctl_len == 1u) {       /* half a close code */
         ws->failed = true;
         return;
      }
      ws->close_code = (ws->ctl_len >= 2u) ? (uint16_t)(((uint32_t)ws->ctl[0] << 8) | ws->ctl[1])
                                           : (uint16_t)WS_CLOSE_NONE;
      ws->closed = true;
   }
}

size_t ws_feed(ws_ctx_t *ws, const uint8_t *in, size_t len, uint8_t *out)
{
   size_t i = 0u, o = 0u;

   if (!ws->open)
      i = feed_handshake(ws, in, len);

   while (!ws->failed && !ws->closed && i < len) {
      uint8_t op = ws->hdr[0] & 0x0Fu;

      if (!ws->in_payload) {         /* collect the header, then judge it whole */
         ws->hdr[ws->hdr_len++] = in[i++];
         if (ws->hdr_len < 2u || ws->hdr_len < ws_header_size(ws->hdr[1]))
            continue;
         if (!header_ok(ws)) {
            ws->failed = true;
            break;
         }
         op = ws->hdr[0] & 0x0Fu;
         ws->left       = ws_header_payload(ws->hdr);
         ws->in_payload = true;
         ws->ctl_len    = 0u;
         if (op < WS_OP_CLOSE) {
            memcpy(out + o, ws->hdr, ws->hdr_len);
            o += ws->hdr_len;
            ws->in_message = (ws->hdr[0] & 0x80u) == 0u;
         }
      }

      {
         size_t n = len - i;
         if (n > ws->left)
            n = ws->left;
         if (op < WS_OP_CLOSE) {
            memcpy(out + o, in + i, n);
            o += n;
         } else {
            memcpy(ws->ctl + ws->ctl_len, in + i, n);
            ws->ctl_len = (uint8_t)(ws->ctl_len + n);
         }
         i += n;
         ws->left -= (uint32_t)n;
      }
      if (ws->left == 0u) {
         ws->in_payload = false;
         ws->hdr_len    = 0u;
         if (op >= WS_OP_CLOSE)
            control_frame(ws, op);
      }
   }
   return o;
}

/* ---- frames to the server ------------------------------------------------ */

size_t ws_build_header(uint8_t out[WS_TX_HDR_MAX], uint8_t op, uint32_t len,
                       const uint8_t mask[4])
{
   size_t n = 0u;
   out[n++] = (uint8_t)(0x80u | op);
   if (len < 126u)
      out[n++] = (uint8_t)(0x80u | len);
   else if (len <= 0xFFFFu) {
      out[n++] = 0x80u | 126u;
      out[n++] = (uint8_t)(len >> 8);
      out[n++] = (uint8_t)len;
   } else {
      out[n++] = 0x80u | 127u;
      for (unsigned int i = 0; i < 4u; i++)
         out[n++] = 0u;
      out[n++] = (uint8_t)(len >> 24);
      out[n++] = (uint8_t)(len >> 16);
      out[n++] = (uint8_t)(len >> 8);
      out[n++] = (uint8_t)len;
   }
   memcpy(out + n, mask, 4u);
   return n + 4u;
}

void ws_mask(uint8_t *dst, const uint8_t *src, size_t len, const uint8_t mask[4],
             uint32_t pos)
{
   for (size_t i = 0; i < len; i++)
      dst[i] = src[i] ^ mask[(pos + i) & 3u];
}

size_t ws_build_control(uint8_t out[6u + WS_CTL_MAX], uint8_t op,
                        const uint8_t *payload, uint8_t len, const uint8_t mask[4])
{
   size_t n = ws_build_header(out, op, len, mask);
   ws_mask(out + n, payload, len, mask, 0u);
   return n + len;
}
