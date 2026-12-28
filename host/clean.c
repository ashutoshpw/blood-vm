// Blood has no cache instructions. This writes the cache line at `at` back to
// memory, for a guest that reads it uncached. x86 caches do that by themselves.
void host_clean(unsigned long at) {
#ifdef __aarch64__
  __asm__ volatile("dsb ishst; dc cvac, %0; dsb sy" : : "r"(at) : "memory");
#else
  (void)at;
#endif
}
