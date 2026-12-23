/* Host tests for the WebSocket codec (net_ws.c): the opening handshake, frame
 * decoding however the bytes are split, what a server may not send, and the
 * frames we build.  Vectors marked RFC are from RFC 6455. */

#include "net_ws.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int checks, failures;
#define CHECK(cond, msg) do { checks++; \
   if (cond) printf("  ok: %s\n", msg); \
   else { printf("  FAIL: %s\n", msg); failures++; } } while (0)

#define HEAD "HTTP/1.1 101 Switching Protocols\r\n"
#define UP   "Upgrade: websocket\r\nConnection: Upgrade\r\n"
#define ACC  "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n"

static ws_ctx_t C;
static uint8_t  OUT[200000];
static size_t   OL;
static bool     overran;

/* Feed bytes in pieces of `step`, each into an exactly sized output buffer so
   that ASan sees an overrun of the documented bound. */
static void feed(const void *in, size_t len, size_t step)
{
   const uint8_t *p = in;
   while (len != 0u) {
      size_t   n   = (len < step) ? len : step;
      uint8_t *out = malloc(n + WS_HDR_MAX);
      size_t   got = ws_feed(&C, p, n, out);
      if (got > n + WS_HDR_MAX || OL + got > sizeof OUT) { overran = true; got = 0u; }
      memcpy(OUT + OL, out, got);
      OL += got;
      free(out);
      p += n;
      len -= n;
   }
}

static const uint8_t RFC_RANDOM[16] = "the sample nonce";
static char KEY[WS_KEY_LEN + 1u];

static void start(void) { ws_start(&C, RFC_RANDOM, KEY); OL = 0u; }
static bool opens(const char *resp, size_t step)
{
   start();
   feed(resp, strlen(resp), step);
   return C.open && !C.failed;
}
static void opened(void) { (void)opens(HEAD UP ACC "\r\n", 1000u); }

/* The frame bytes make the decoder fail. */
static bool rejects(const void *in, size_t len)
{
   opened();
   feed(in, len, 1u);
   return C.failed && !C.closed;
}

int main(void)
{
   printf("== WebSocket handshake ==\n");
   start();
   CHECK(strcmp(KEY, "dGhlIHNhbXBsZSBub25jZQ==") == 0, "RFC 1.3: key");
   CHECK(strcmp(C.accept, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=") == 0, "RFC 1.3: accept");
   {
      char   req[300];
      size_t n = ws_build_request(req, sizeof req, "h.example", 80, false, "/chat?x=1", KEY);
      CHECK(n == strlen(req) && strcmp(req,
            "GET /chat?x=1 HTTP/1.1\r\nHost: h.example\r\nUpgrade: websocket\r\n"
            "Connection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
            "Sec-WebSocket-Version: 13\r\n") == 0, "request");
      ws_build_request(req, sizeof req, "h", 443, true, "/", KEY);
      CHECK(strstr(req, "Host: h\r\n") != NULL, "wss: 443 is not spelt out");
      ws_build_request(req, sizeof req, "h", 443, false, "/", KEY);
      CHECK(strstr(req, "Host: h:443\r\n") != NULL, "ws: 443 is");
      CHECK(ws_build_request(req, n, "h.example", 80, false, "/chat?x=1", KEY) == 0u
            && ws_build_request(req, n + 1u, "h.example", 80, false, "/chat?x=1", KEY) == n,
            "a request that does not fit is refused, one that just does is not");
   }
   CHECK(opens(HEAD UP ACC "\r\n", 1000u) && C.http_code == 101u, "101 opens");
   CHECK(opens(HEAD UP ACC "\r\n", 1u), "one byte at a time");
   CHECK(opens("HTTP/1.1 101\r\nX: y\r\nUPGRADE:WebSocket\r\nconnection: keep-alive, upgrade\r\n"
               ACC "\r\n", 7u), "names, tokens and lists in any case");
   CHECK(opens("HTTP/1.1 101 x\nUpgrade: websocket\nConnection: Upgrade\n"
               "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\n\n", 9u), "bare LF line ends");
   {
      char big[1000];
      int  n = snprintf(big, sizeof big, HEAD "Set-Cookie: %0600d\r\n" UP ACC "\r\n", 0);
      CHECK(n < (int)sizeof big && opens(big, 13u), "a long header is passed over");
   }
   opened();
   CHECK(!opens(HEAD UP "\r\n", 5u) && C.failed, "no accept: refused");
   CHECK(!opens(HEAD UP "Sec-WebSocket-Accept: t3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n", 5u) && C.failed,
         "wrong accept: refused");
   CHECK(!opens(HEAD UP "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=x\r\n\r\n", 5u),
         "accept with more after it: refused");
   CHECK(!opens(HEAD "Upgrade: websocket\r\n" ACC "\r\n", 5u) && C.failed, "no Connection: refused");
   CHECK(!opens(HEAD "Connection: Upgrade\r\nUpgrade: h2c\r\n" ACC "\r\n", 5u) && C.failed,
         "another protocol: refused");
   CHECK(!opens(HEAD UP ACC "Sec-WebSocket-Extensions: permessage-deflate\r\n\r\n", 5u) && C.failed,
         "an extension we did not offer: refused");
   CHECK(!opens("HTTP/1.1 404 Not Found\r\n\r\n", 5u) && C.failed && C.http_code == 404u,
         "404: refused, with its code");
   CHECK(!opens("SSH-2.0-x\r\n", 5u) && C.failed && C.http_code == 0u, "not HTTP: refused");
   CHECK(!opens("HTTP/1.1 4\r\n", 5u) && C.failed && C.http_code == 0u, "cut status line: refused");
   start();
   feed(HEAD, strlen(HEAD), 100u);
   for (int i = 0; i < 20000 && !C.failed; i++) feed("a", 1u, 1u);
   CHECK(C.failed, "an endless head is given up on");
   CHECK(ws_headers_ok("", 0u) && ws_headers_ok("A: b\r\nC: d\r\n", 12u), "headers accepted");
   CHECK(!ws_headers_ok("A: b", 4u) && !ws_headers_ok("A: b\r", 5u) && !ws_headers_ok("A: b\n", 5u)
         && !ws_headers_ok("A: b\r\n\r\n", 8u) && !ws_headers_ok("Ab\r\n", 4u)
         && !ws_headers_ok(": b\r\n", 5u) && !ws_headers_ok("A: \0\r\n", 6u),
         "headers that would break the request refused");

   printf("== WebSocket frames from the server ==\n");
   {
      static const char s[] = HEAD UP ACC "\r\n" "\x81\x05Hello";
      start();
      feed(s, sizeof s - 1u, 1000u);
      CHECK(C.open && OL == 7u && memcmp(OUT, "\x81\x05Hello", 7) == 0,
            "RFC 5.7 text, in the same segment as the handshake");
   }
   opened();
   feed("\x01\x03Hel\x89\x05Hello\x80\x02lo", 5u + 7u + 4u, 1u);
   CHECK(OL == 9u && memcmp(OUT, "\x01\x03Hel\x80\x02lo", 9) == 0 && !C.failed, "RFC 5.7 fragments");
   CHECK(C.pong_due && C.pong_len == 5u && memcmp(C.pong, "Hello", 5) == 0,
         "RFC 5.7 ping between them wants its pong");
   opened(); feed("\x8a\x02hi\x82\x00", 6u, 1u);
   CHECK(OL == 2u && !C.pong_due && !C.failed, "a pong is dropped, an empty message kept");
   {
      static const size_t lens[] = { 0u, 1u, 125u, 126u, 127u, 5000u, 65535u, 65536u, 70000u };
      static uint8_t f[80000];
      bool ok = true;
      for (size_t k = 0; k < sizeof lens / sizeof lens[0]; k++) {
         size_t len = lens[k], h = 0u;
         f[h++] = 0x82u;
         if (len < 126u) f[h++] = (uint8_t)len;
         else if (len <= 0xFFFFu) { f[h++] = 126u; f[h++] = (uint8_t)(len >> 8); f[h++] = (uint8_t)len; }
         else { f[h++] = 127u; for (int i = 0; i < 5; i++) f[h++] = 0u;
                f[h++] = (uint8_t)(len >> 16); f[h++] = (uint8_t)(len >> 8); f[h++] = (uint8_t)len; }
         for (size_t i = 0; i < len; i++) f[h + i] = (uint8_t)(i * 7u);
         opened();
         feed(f, h + len, 1460u);
         ok = ok && OL == h + len && memcmp(OUT, f, OL) == 0 && !C.failed
              && ws_header_size(f[1]) == h && ws_header_payload(f) == len;
      }
      CHECK(ok, "frames of every length form");
   }
   opened(); feed("\x88\x05\x03\xe8" "bye\x81\x01x", 10u, 1u);
   CHECK(C.closed && C.close_code == 1000u && OL == 0u, "close, and nothing after it");
   opened(); feed("\x88\x00", 2u, 1u);
   CHECK(C.closed && C.close_code == WS_CLOSE_NONE, "close without a code");
   CHECK(rejects("\x88\x01\x03", 3u), "close with half a code refused");
   CHECK(rejects("\xC1\x00", 2u) && rejects("\xA1\x00", 2u) && rejects("\x91\x00", 2u), "reserved bits refused");
   CHECK(rejects("\x81\x81", 2u), "a masked frame refused");
   CHECK(rejects("\x83\x00", 2u) && rejects("\x8b\x00", 2u) && rejects("\x8f\x00", 2u), "unknown opcodes refused");
   CHECK(rejects("\x80\x00", 2u), "continuation of nothing refused");
   CHECK(rejects("\x01\x00\x81\x00", 4u), "a new message inside another refused");
   CHECK(rejects("\x09\x00", 2u), "a fragmented ping refused");
   CHECK(rejects("\x89\x7e\x00\x7e", 4u), "a long ping refused");
   CHECK(rejects("\x82\x7f\x00\x00\x00\x01\x00\x00\x00\x00", 10u), "over 32 bits of length refused");

   printf("== WebSocket frames to the server ==\n");
   {
      static const uint8_t mask[4] = { 0x37, 0xfa, 0x21, 0x3d };
      uint8_t f[6u + WS_CTL_MAX], h[WS_TX_HDR_MAX], a[11], b[11];
      CHECK(ws_build_control(f, WS_OP_TEXT, (const uint8_t *)"Hello", 5u, mask) == 11u
            && memcmp(f, "\x81\x85\x37\xfa\x21\x3d\x7f\x9f\x4d\x51\x58", 11) == 0, "RFC 5.7 masked Hello");
      CHECK(ws_build_header(h, WS_OP_BINARY, 125u, mask) == 6u && h[1] == 0xFDu, "header, 125");
      CHECK(ws_build_header(h, WS_OP_BINARY, 126u, mask) == 8u && memcmp(h, "\x82\xfe\x00\x7e", 4) == 0, "header, 126");
      CHECK(ws_build_header(h, WS_OP_BINARY, 65535u, mask) == 8u && memcmp(h, "\x82\xfe\xff\xff", 4) == 0, "header, 65535");
      CHECK(ws_build_header(h, WS_OP_BINARY, 65536u, mask) == 14u
            && memcmp(h, "\x82\xff\0\0\0\0\0\x01\0\0\x37\xfa\x21\x3d", 14) == 0, "header, 65536");
      ws_mask(a, (const uint8_t *)"Hello world", 11u, mask, 0u);
      ws_mask(b, (const uint8_t *)"Hel", 3u, mask, 0u);
      ws_mask(b + 3, (const uint8_t *)"lo world", 8u, mask, 3u);
      CHECK(memcmp(a, b, 11) == 0, "masking in pieces is the same");
   }

   printf("== WebSocket fuzz ==\n");
   {
      uint32_t s = 1u;
      bool     same = true;
      #define RND() (s = s * 1103515245u + 12345u, (uint8_t)(s >> 17))
      for (int round = 0; round < 20000; round++) {
         static uint8_t in[600], first[1000];
         size_t len = 0u, ol;
         bool   failed, closed;
         while (len < 300u) {          /* mostly plausible frames */
            uint8_t n = RND() & 0x3Fu;
            in[len++] = (RND() & 15u) ? (uint8_t)"\x81\x01\x00\x80\x89\x8a\x82\x88"[RND() & 7u] : (uint8_t)RND();
            in[len++] = (RND() & 31u) ? n : (uint8_t)RND();
            for (unsigned int i = 0; i < n; i++) in[len++] = RND();
         }
         opened(); feed(in, len, len);
         memcpy(first, OUT, OL);
         ol = OL; failed = C.failed; closed = C.closed;
         opened(); feed(in, len, 1u + (RND() & 31u));
         if (OL != ol || memcmp(first, OUT, OL) != 0 || C.failed != failed || C.closed != closed)
            same = false;
      }
      CHECK(same, "20000 random streams decode the same however they are split");
      CHECK(!overran, "never more output than input + WS_HDR_MAX");
   }

   printf("\n%d checks, %d failures\n", checks, failures);
   return failures ? 1 : 0;
}
