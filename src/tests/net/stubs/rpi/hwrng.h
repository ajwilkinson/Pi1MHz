/* Test stub: hardware RNG, a counting pattern the test can predict; the test
   sets g_rng_fail to stop it. */
#ifndef STUB_HWRNG_H
#define STUB_HWRNG_H
#include <stdint.h>
extern int      g_rng_fail;             /* defined in test_net.c */
extern uint32_t g_rng_next;
static inline void hwrng_start(void) { }
static inline int hwrng_word(uint32_t *out, uint32_t wait_us)
{
   (void)wait_us;
   if (g_rng_fail) return -1;
   g_rng_next = g_rng_next * 1103515245u + 12345u;
   *out = g_rng_next;
   return 0;
}
#endif
