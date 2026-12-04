// Copyright 2025 ETH Zurich and University of Bologna.
//
// SPDX-License-Identifier: Apache-2.0
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//    http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// Author: Zexin Fu     <zexifu@iis.ee.ethz.ch>

#include <stddef.h>
#include <stdint.h>
#include "printf.h"
#include "printf_lock.h"


void __attribute__((noinline)) scalar_memcpy32_8bit(void* dst, const void* src, size_t len_bytes) {
    uint8_t*  d = (uint8_t*)dst;
    const uint8_t* s = (const uint8_t*)src;
    for (size_t i = 0; i < len_bytes; ++i) {
        d[i] = s[i];
    }
}

void __attribute__((noinline)) scalar_memcpy32_32bit(void* dst, const void* src, size_t len_bytes) {
    uint32_t*      d32   = (uint32_t*)dst;
    const uint32_t* s32   = (const uint32_t*)src;
    size_t         word_size = sizeof(uint32_t);
    size_t         n_words   = len_bytes / word_size;
    size_t         i;

    // 1) Copy full 32-bit words
    for (i = 0; i < n_words; ++i) {
        d32[i] = s32[i];
    }

    // 2) Copy remaining bytes
    uint8_t*      d8 = (uint8_t*)(d32 + n_words);
    const uint8_t* s8 = (const uint8_t*)(s32 + n_words);
    size_t         tail = len_bytes - n_words * word_size;

    for (i = 0; i < tail; ++i) {
        d8[i] = s8[i];
    }
}


void scalar_memcpy32_32bit_unrolled(void* dst, const void* src, size_t len_bytes) {
    uint32_t*       d32      = (uint32_t*)dst;
    const uint32_t* s32      = (const uint32_t*)src;
    const size_t    word_size= sizeof(uint32_t);

    size_t n_words = len_bytes / word_size;
    size_t blocks  = n_words / 4;    // how many 4-word groups
    size_t rem_w   = n_words % 4;    // leftover words
    size_t i;

    // 1) copy blocks of 4 words
    while (blocks--) {
        d32[0] = s32[0];
        d32[1] = s32[1];
        d32[2] = s32[2];
        d32[3] = s32[3];
        d32 += 4;
        s32 += 4;
    }

    // 2) copy remaining 1–3 words
    for (i = 0; i < rem_w; ++i) {
        d32[i] = s32[i];
    }
    d32 += rem_w;
    s32 += rem_w;

    // 3) copy final 0–3 bytes
    {
        uint8_t*       d8    = (uint8_t*)d32;
        const uint8_t* s8    = (const uint8_t*)s32;
        size_t         tail  = len_bytes - n_words * word_size;
        for (i = 0; i < tail; ++i) {
            d8[i] = s8[i];
        }
    }
}




/* VLMAX at e32/m8 of this hart, queried once (0 = not yet). It is per hart and fixed for the run:
   on dual-thread builds a thread whose Spatz lock is free gets half the VRF, and RLC never takes
   the lock. Cached because a vsetvli whose result is used stalls Snitch until Spatz answers. */
static __thread size_t vlmax_e32m8_q;

static inline size_t vlmax_e32m8(void) {
  size_t v = vlmax_e32m8_q;
  if (!v) {
    asm volatile("vsetvli %0, zero, e32, m8, ta, ma" : "=r"(v));
    vlmax_e32m8_q = v;
  }
  return v;
}

/* Vector copy that strides by the hart's VLMAX, so it is correct for any vector length (a copy
   that assumes VLEN = 512 skips half of every chunk on a dual-thread hart). Chunks rotate over the
   four m8 groups: a load into a group whose store still waits for its own load data would stall
   issue (WAR), so no group is reused before the next round of four; the partial chunk uses v24.
   No vsetvli result is used, so Snitch never waits for Spatz. */
static inline void vector_copy32_vla(uint32_t* d32, const uint32_t* s32, size_t words) {
  const size_t vlmax = vlmax_e32m8();
  asm volatile("vsetvli zero, %0, e32, m8, ta, ma" :: "r"(vlmax));
  while (words >= 4 * vlmax) {
    asm volatile("vle32.v v0, (%0)" :: "r"(s32) : "memory");
    asm volatile("vle32.v v8, (%0)" :: "r"(s32 + vlmax) : "memory");
    asm volatile("vle32.v v16, (%0)" :: "r"(s32 + 2 * vlmax) : "memory");
    asm volatile("vle32.v v24, (%0)" :: "r"(s32 + 3 * vlmax) : "memory");
    asm volatile("vse32.v v0, (%0)" :: "r"(d32) : "memory");
    asm volatile("vse32.v v8, (%0)" :: "r"(d32 + vlmax) : "memory");
    asm volatile("vse32.v v16, (%0)" :: "r"(d32 + 2 * vlmax) : "memory");
    asm volatile("vse32.v v24, (%0)" :: "r"(d32 + 3 * vlmax) : "memory");
    s32 += 4 * vlmax;
    d32 += 4 * vlmax;
    words -= 4 * vlmax;
  }
  /* full chunks and their word count without a multiply (mul goes through the offload path) */
  const size_t full = (words >= 3 * vlmax) ? 3 : (words >= 2 * vlmax) ? 2 : (words >= vlmax) ? 1 : 0;
  const size_t done = (full == 3) ? 3 * vlmax : (full == 2) ? 2 * vlmax : (full == 1) ? vlmax : 0;
  const size_t part = words - done;
  /* All loads first, so their memory latencies overlap: a load queued behind a store waits for
     that store's own load data. */
  if (full > 0) asm volatile("vle32.v v0, (%0)" :: "r"(s32) : "memory");
  if (full > 1) asm volatile("vle32.v v8, (%0)" :: "r"(s32 + vlmax) : "memory");
  if (full > 2) asm volatile("vle32.v v16, (%0)" :: "r"(s32 + 2 * vlmax) : "memory");
  if (part) {
    asm volatile("vsetvli zero, %0, e32, m8, ta, ma" :: "r"(part));
    asm volatile("vle32.v v24, (%0)" :: "r"(s32 + done) : "memory");
    asm volatile("vsetvli zero, %0, e32, m8, ta, ma" :: "r"(vlmax));
  }
  if (full > 0) asm volatile("vse32.v v0, (%0)" :: "r"(d32) : "memory");
  if (full > 1) asm volatile("vse32.v v8, (%0)" :: "r"(d32 + vlmax) : "memory");
  if (full > 2) asm volatile("vse32.v v16, (%0)" :: "r"(d32 + 2 * vlmax) : "memory");
  if (part) {
    asm volatile("vsetvli zero, %0, e32, m8, ta, ma" :: "r"(part));
    asm volatile("vse32.v v24, (%0)" :: "r"(d32 + done) : "memory");
  }
}

/* Any length: vector body (multiple of 4 words, as the tuned copies did), then 0-3 words and
   0-3 bytes scalar. */
static inline void vector_memcpy32_vla(void* dst, const void* src, size_t len_bytes) {
  uint32_t* d32 = (uint32_t*)dst;
  const uint32_t* s32 = (const uint32_t*)src;
  const size_t word_count = len_bytes / sizeof(uint32_t);
  const size_t body = word_count & ~(size_t)3;
  vector_copy32_vla(d32, s32, body);
  for (size_t i = body; i < word_count; i++) d32[i] = s32[i];
  uint8_t* d8 = (uint8_t*)(d32 + word_count);
  const uint8_t* s8 = (const uint8_t*)(s32 + word_count);
  for (size_t i = 0; i < len_bytes - word_count * sizeof(uint32_t); i++) d8[i] = s8[i];
}


/* Tuned copies for VLEN = 512 (original code). */
static void __attribute__((noinline)) vector_memcpy32_m4_opt_v512(void* dst,
                                                     const void* src,
                                                     size_t len_bytes) {
  uint32_t* d32 = (uint32_t*)dst;
  const uint32_t* s32 = (const uint32_t*)src;

  const size_t word_size       = sizeof(uint32_t);   
  const size_t VLEN_BITS       = 512;
  const size_t M               = 4;
  const size_t elems_per_vreg  = (VLEN_BITS * M) / (8 * word_size); // 2048/32 = 64
  const size_t big_regs        = 8;                                // v0,4,…,28
  const size_t big_chunk_words = elems_per_vreg * big_regs;        // 64*8 = 512 words
  size_t vl, avl;

  size_t word_count = len_bytes / word_size;
  size_t copied     = 0;

  // 1. Big unrolled chunks
  while (word_count - copied >= big_chunk_words) {
    avl = big_chunk_words;
    asm volatile("vsetvli %0, %1, e32, m4, ta, ma" : "=r"(vl) : "r"(avl));

    // DEBUG_PRINTF_LOCK_ACQUIRE(&printf_lock);
    // DEBUG_PRINTF("[core %u][vector_memcpy32_m4_opt vec_big] vl = %d, avl = %d, copied = %d, word_count = %d, copied_byte_count = %d/%d\n", 
    //     snrt_cluster_core_idx(),
    //     vl, avl, copied, word_count, copied * word_size, len_bytes);
    // DEBUG_PRINTF_LOCK_RELEASE(&printf_lock);

    // pipeline 8 loads
    asm volatile("vle32.v v0,  (%0)" :: "r"(s32 + copied + 0*elems_per_vreg));
    asm volatile("vle32.v v4,  (%0)" :: "r"(s32 + copied + 1*elems_per_vreg));
    asm volatile("vle32.v v8,  (%0)" :: "r"(s32 + copied + 2*elems_per_vreg));
    asm volatile("vle32.v v12, (%0)" :: "r"(s32 + copied + 3*elems_per_vreg));
    asm volatile("vle32.v v16, (%0)" :: "r"(s32 + copied + 4*elems_per_vreg));
    asm volatile("vle32.v v20, (%0)" :: "r"(s32 + copied + 5*elems_per_vreg));
    asm volatile("vle32.v v24, (%0)" :: "r"(s32 + copied + 6*elems_per_vreg));
    asm volatile("vle32.v v28, (%0)" :: "r"(s32 + copied + 7*elems_per_vreg));

    // pipeline 8 stores
    asm volatile("vse32.v v0,  (%0)" :: "r"(d32 + copied + 0*elems_per_vreg));
    asm volatile("vse32.v v4,  (%0)" :: "r"(d32 + copied + 1*elems_per_vreg));
    asm volatile("vse32.v v8,  (%0)" :: "r"(d32 + copied + 2*elems_per_vreg));
    asm volatile("vse32.v v12, (%0)" :: "r"(d32 + copied + 3*elems_per_vreg));
    asm volatile("vse32.v v16, (%0)" :: "r"(d32 + copied + 4*elems_per_vreg));
    asm volatile("vse32.v v20, (%0)" :: "r"(d32 + copied + 5*elems_per_vreg));
    asm volatile("vse32.v v24, (%0)" :: "r"(d32 + copied + 6*elems_per_vreg));
    asm volatile("vse32.v v28, (%0)" :: "r"(d32 + copied + 7*elems_per_vreg));

    copied += big_chunk_words;
  }

  // 2. Medium smaller vector chunks (up to VL, rounded to multiple of 4)
  while (word_count - copied >= 4) {
    size_t rem      = word_count - copied;
    avl      = rem > elems_per_vreg ? elems_per_vreg : (rem & ~((size_t)3));
    if (!avl) break;

    asm volatile("vsetvli %0, %1, e32, m4, ta, ma" : "=r"(vl) : "r"(avl));

    // DEBUG_PRINTF_LOCK_ACQUIRE(&printf_lock);
    // DEBUG_PRINTF("[core %u][vector_memcpy32_m4_opt vec_med] vl = %d, avl = %d, copied = %d, word_count = %d, copied_byte_count = %d/%d\n", 
    //     snrt_cluster_core_idx(),
    //     vl, avl, copied, word_count, copied * word_size, len_bytes);
    // DEBUG_PRINTF_LOCK_RELEASE(&printf_lock);

    asm volatile("vle32.v v0, (%0)" :: "r"(s32 + copied));
    asm volatile("vse32.v v0, (%0)" :: "r"(d32 + copied));

    copied += avl;
  }

  // 3. Scalar tail for final <4 words and <word_size bytes
//   DEBUG_PRINTF_LOCK_ACQUIRE(&printf_lock);
//   DEBUG_PRINTF("[core %u][vector_memcpy32_m4_opt sca_32b] copied_byte_count = %d/%d\n", 
//         snrt_cluster_core_idx(),
//         copied * word_size, len_bytes);
//   DEBUG_PRINTF_LOCK_RELEASE(&printf_lock);

  for (; copied < word_count; ++copied) {
    d32[copied] = s32[copied];
  }
  // byte‐wise remainder
  uint8_t* d8 = (uint8_t*)(d32 + copied);
  const uint8_t* s8 = (const uint8_t*)(s32 + copied);
  size_t tail = len_bytes - word_count * word_size;

//   DEBUG_PRINTF_LOCK_ACQUIRE(&printf_lock);
//   DEBUG_PRINTF("[core %u][vector_memcpy32_m4_opt sca_8b] tail = %d, copied_byte_count = %d/%d\n", 
//         snrt_cluster_core_idx(),
//         tail, copied * word_size, len_bytes);
//   DEBUG_PRINTF_LOCK_RELEASE(&printf_lock);

  for (size_t i = 0; i < tail; ++i) {
    d8[i] = s8[i];
  }
}



static void __attribute__((noinline)) vector_memcpy32_m8_opt_v512(void* dst,
                                                     const void* src,
                                                     size_t len_bytes) {
  uint32_t* d32 = (uint32_t*)dst;
  const uint32_t* s32 = (const uint32_t*)src;

  const size_t word_size       = sizeof(uint32_t);
  const size_t VLEN_BITS       = 512;
  const size_t M               = 8;
  const size_t elems_per_vreg  = (VLEN_BITS * M) / (8 * word_size); // 4096/32 = 128
  const size_t big_regs        = 4;                                 // v0,8,16,24
  const size_t big_chunk_words = elems_per_vreg * big_regs;         // 128*4 = 512 words
  size_t vl, avl;

  size_t word_count = len_bytes / word_size;
  size_t copied     = 0;

  // 1. Big unrolled chunks, multiple of 2048 bytes (512 words)
  while (word_count - copied >= big_chunk_words) {
    avl = big_chunk_words;
    asm volatile("vsetvli %0, %1, e32, m8, ta, ma" : "=r"(vl) : "r"(avl));

    asm volatile("vle32.v v0,  (%0)" :: "r"(s32 + copied + 0*elems_per_vreg));
    asm volatile("vle32.v v8,  (%0)" :: "r"(s32 + copied + 1*elems_per_vreg));
    asm volatile("vse32.v v0,  (%0)" :: "r"(d32 + copied + 0*elems_per_vreg));
    asm volatile("vse32.v v8,  (%0)" :: "r"(d32 + copied + 1*elems_per_vreg));

    asm volatile("vle32.v v16, (%0)" :: "r"(s32 + copied + 2*elems_per_vreg));
    asm volatile("vle32.v v24, (%0)" :: "r"(s32 + copied + 3*elems_per_vreg));
    asm volatile("vse32.v v16, (%0)" :: "r"(d32 + copied + 2*elems_per_vreg));
    asm volatile("vse32.v v24, (%0)" :: "r"(d32 + copied + 3*elems_per_vreg));

    copied += big_chunk_words;
  }

  // 2. Medium smaller vector chunks
  while (word_count - copied >= 4) {
    size_t rem      = word_count - copied;
    avl      = rem > elems_per_vreg ? elems_per_vreg : (rem & ~((size_t)3));
    if (!avl) break;

    asm volatile("vsetvli %0, %1, e32, m8, ta, ma" : "=r"(vl) : "r"(avl));
    asm volatile("vle32.v v0, (%0)" :: "r"(s32 + copied));
    asm volatile("vse32.v v0, (%0)" :: "r"(d32 + copied));

    copied += avl;
  }

  // 3. Scalar tail
  for (; copied < word_count; ++copied) {
    d32[copied] = s32[copied];
  }
  uint8_t* d8 = (uint8_t*)(d32 + copied);
  const uint8_t* s8 = (const uint8_t*)(s32 + copied);
  size_t tail = len_bytes - word_count * word_size;
  for (size_t i = 0; i < tail; ++i) {
    d8[i] = s8[i];
  }
}



static void __attribute__((noinline))
vector_memcpy32_m4_general_opt_v512(void*       dst,
                                const void* src,
                                size_t      len_bytes)
{
    uint32_t*       d32            = (uint32_t*)dst;
    const uint32_t* s32            = (const uint32_t*)src;
    const size_t    word_size      = sizeof(uint32_t);
    const size_t    VLEN_BITS      = 512;
    const size_t    M              = 4;      // m4 grouping
    const size_t    elems_per_vreg = (VLEN_BITS * M) / (8 * word_size); // = 64 words
    const size_t    max_groups     = 32 / M;  // 8 register groups (v0…v28)

    size_t word_count = len_bytes / word_size;
    size_t copied     = 0;
    size_t vl;    // will hold the actual VL returned by vsetvli

    // 1) Big‐chunk unroll
    size_t big_chunks = word_count / elems_per_vreg;
    if (big_chunks > max_groups) big_chunks = max_groups;
    size_t big_chunk_w = big_chunks * elems_per_vreg;

    if (big_chunk_w) {
      while (word_count - copied >= big_chunk_w) {
        // configure VL = big_chunk_w (multiple of elems_per_vreg, hence of 4)
        asm volatile("vsetvli %0, %1, e32, m4, ta, ma"
                     : "=r"(vl) : "r"(big_chunk_w));

        // pipeline loads into v0, v4, … v((big_chunks-1)*4)
        if (big_chunks > 0)  asm volatile("vle32.v v0,  (%0)" :: "r"(s32 + copied + 0*elems_per_vreg));
        if (big_chunks > 1)  asm volatile("vle32.v v4,  (%0)" :: "r"(s32 + copied + 1*elems_per_vreg));
        if (big_chunks > 2)  asm volatile("vle32.v v8,  (%0)" :: "r"(s32 + copied + 2*elems_per_vreg));
        if (big_chunks > 3)  asm volatile("vle32.v v12, (%0)" :: "r"(s32 + copied + 3*elems_per_vreg));
        if (big_chunks > 4)  asm volatile("vle32.v v16, (%0)" :: "r"(s32 + copied + 4*elems_per_vreg));
        if (big_chunks > 5)  asm volatile("vle32.v v20, (%0)" :: "r"(s32 + copied + 5*elems_per_vreg));
        if (big_chunks > 6)  asm volatile("vle32.v v24, (%0)" :: "r"(s32 + copied + 6*elems_per_vreg));
        if (big_chunks > 7)  asm volatile("vle32.v v28, (%0)" :: "r"(s32 + copied + 7*elems_per_vreg));

        // pipeline stores from those same registers
        if (big_chunks > 0)  asm volatile("vse32.v v0,  (%0)" :: "r"(d32 + copied + 0*elems_per_vreg));
        if (big_chunks > 1)  asm volatile("vse32.v v4,  (%0)" :: "r"(d32 + copied + 1*elems_per_vreg));
        if (big_chunks > 2)  asm volatile("vse32.v v8,  (%0)" :: "r"(d32 + copied + 2*elems_per_vreg));
        if (big_chunks > 3)  asm volatile("vse32.v v12, (%0)" :: "r"(d32 + copied + 3*elems_per_vreg));
        if (big_chunks > 4)  asm volatile("vse32.v v16, (%0)" :: "r"(d32 + copied + 4*elems_per_vreg));
        if (big_chunks > 5)  asm volatile("vse32.v v20, (%0)" :: "r"(d32 + copied + 5*elems_per_vreg));
        if (big_chunks > 6)  asm volatile("vse32.v v24, (%0)" :: "r"(d32 + copied + 6*elems_per_vreg));
        if (big_chunks > 7)  asm volatile("vse32.v v28, (%0)" :: "r"(d32 + copied + 7*elems_per_vreg));

        copied += big_chunk_w;
      }
    }

    // 2) Medium chunks ≥4 words
    while (word_count - copied >= 4) {
      size_t rem = word_count - copied;
      // round down to multiple of 4, up to elems_per_vreg
      size_t avl = rem > elems_per_vreg ? elems_per_vreg
                                        : (rem & ~((size_t)3));
      if (!avl) break;

      asm volatile("vsetvli %0, %1, e32, m4, ta, ma"
                   : "=r"(vl) : "r"(avl));
      asm volatile("vle32.v v0, (%0)" :: "r"(s32 + copied));
      asm volatile("vse32.v v0, (%0)" :: "r"(d32 + copied));
      copied += avl;
    }

    // 3) Inline‐asm unrolled word‐tail (0–3 words)
    {
      size_t word_tail = word_count - copied;
      switch (word_tail) {
        case 3:
          asm volatile(
            "lw t0,  0(%[s])\n"
            "lw t1,  4(%[s])\n"
            "lw t2,  8(%[s])\n"
            "sw t0,  0(%[d])\n"
            "sw t1,  4(%[d])\n"
            "sw t2,  8(%[d])\n"
            :
            : [s]"r"(s32 + copied), [d]"r"(d32 + copied)
            : "t0","t1","t2","memory"
          );
          copied += 3;
          break;
        case 2:
          asm volatile(
            "lw t0, 0(%[s])\n"
            "lw t1, 4(%[s])\n"
            "sw t0, 0(%[d])\n"
            "sw t1, 4(%[d])\n"
            :
            : [s]"r"(s32 + copied), [d]"r"(d32 + copied)
            : "t0","t1","memory"
          );
          copied += 2;
          break;
        case 1:
          asm volatile(
            "lw t0, 0(%[s])\n"
            "sw t0, 0(%[d])\n"
            :
            : [s]"r"(s32 + copied), [d]"r"(d32 + copied)
            : "t0","memory"
          );
          copied += 1;
          break;
        default:
          break;
      }
    }

    // 4) Inline‐asm unrolled byte‐tail (0–3 bytes)
    {
      uint8_t*       d8        = (uint8_t*)(d32 + copied);
      const uint8_t* s8        = (const uint8_t*)(s32 + copied);
      size_t         byte_tail = len_bytes - word_count * word_size;
      switch (byte_tail) {
        case 3:
          asm volatile(
            "lb t0, 0(%[s])\n"
            "lb t1, 1(%[s])\n"
            "lb t2, 2(%[s])\n"
            "sb t0, 0(%[d])\n"
            "sb t1, 1(%[d])\n"
            "sb t2, 2(%[d])\n"
            :
            : [s]"r"(s8), [d]"r"(d8)
            : "t0","t1","t2","memory"
          );
          break;
        case 2:
          asm volatile(
            "lb t0, 0(%[s])\n"
            "lb t1, 1(%[s])\n"
            "sb t0, 0(%[d])\n"
            "sb t1, 1(%[d])\n"
            :
            : [s]"r"(s8), [d]"r"(d8)
            : "t0","t1","memory"
          );
          break;
        case 1:
          asm volatile(
            "lb t0, 0(%[s])\n"
            "sb t0, 0(%[d])\n"
            :
            : [s]"r"(s8), [d]"r"(d8)
            : "t0","memory"
          );
          break;
        default:
          break;
      }
    }
}




static void __attribute__((noinline))
vector_memcpy32_m8_m4_general_opt_v512(void*       dst,
                                const void* src,
                                size_t      len_bytes)
{
    uint32_t*       d32            = (uint32_t*)dst;
    const uint32_t* s32            = (const uint32_t*)src;
    const size_t    word_size      = sizeof(uint32_t);
    const size_t    VLEN_BITS      = 512;
    const size_t    word_count     = len_bytes / word_size;
    size_t          copied         = 0;
    size_t          vl;    // capture VL from vsetvli

    // === 1) Big‐chunk unroll with m8 (4 groups of 128 words) ===
    {
      const size_t elems_vreg8  = (VLEN_BITS * 8) / (8 * word_size); // 128 words
      const size_t max_groups8  = 32 / 8;                            // 4 groups
      size_t       big_chunks8  = word_count / elems_vreg8;
      if (big_chunks8 > max_groups8) big_chunks8 = max_groups8;
      size_t       big_chunk_w8 = big_chunks8 * elems_vreg8;

      if (big_chunk_w8) {
        while (word_count - copied >= big_chunk_w8) {
          // set VL for e32,m8
          asm volatile("vsetvli %0, %1, e32, m8, ta, ma"
                       : "=r"(vl) : "r"(big_chunk_w8));

          // pipeline loads into v0, v8, v16, v24
          if (big_chunks8 > 0)  asm volatile("vle32.v v0,  (%0)"  :: "r"(s32 + copied + 0*elems_vreg8));
          if (big_chunks8 > 1)  asm volatile("vle32.v v8,  (%0)"  :: "r"(s32 + copied + 1*elems_vreg8));
          if (big_chunks8 > 2)  asm volatile("vle32.v v16, (%0)"  :: "r"(s32 + copied + 2*elems_vreg8));
          if (big_chunks8 > 3)  asm volatile("vle32.v v24, (%0)"  :: "r"(s32 + copied + 3*elems_vreg8));

          // pipeline stores
          if (big_chunks8 > 0)  asm volatile("vse32.v v0,  (%0)"  :: "r"(d32 + copied + 0*elems_vreg8));
          if (big_chunks8 > 1)  asm volatile("vse32.v v8,  (%0)"  :: "r"(d32 + copied + 1*elems_vreg8));
          if (big_chunks8 > 2)  asm volatile("vse32.v v16, (%0)"  :: "r"(d32 + copied + 2*elems_vreg8));
          if (big_chunks8 > 3)  asm volatile("vse32.v v24, (%0)"  :: "r"(d32 + copied + 3*elems_vreg8));

          copied += big_chunk_w8;
        }
      }
    }

    // === 2) Big‐chunk unroll with m4 (8 groups of 64 words) ===
    {
      const size_t elems_vreg4  = (VLEN_BITS * 4) / (8 * word_size); //  64 words
      const size_t max_groups4  = 32 / 4;                            //   8 groups
      size_t       big_chunks4  = (word_count - copied) / elems_vreg4;
      if (big_chunks4 > max_groups4) big_chunks4 = max_groups4;
      size_t       big_chunk_w4 = big_chunks4 * elems_vreg4;

      if (big_chunk_w4) {
        while (word_count - copied >= big_chunk_w4) {
          // set VL for e32,m4
          asm volatile("vsetvli %0, %1, e32, m4, ta, ma"
                       : "=r"(vl) : "r"(big_chunk_w4));

          // pipeline loads into v0, v4, … v((big_chunks4-1)*4)
          if (big_chunks4 > 0)  asm volatile("vle32.v v0,  (%0)"  :: "r"(s32 + copied + 0*elems_vreg4));
          if (big_chunks4 > 1)  asm volatile("vle32.v v4,  (%0)"  :: "r"(s32 + copied + 1*elems_vreg4));
          if (big_chunks4 > 2)  asm volatile("vle32.v v8,  (%0)"  :: "r"(s32 + copied + 2*elems_vreg4));
          if (big_chunks4 > 3)  asm volatile("vle32.v v12, (%0)"  :: "r"(s32 + copied + 3*elems_vreg4));
          if (big_chunks4 > 4)  asm volatile("vle32.v v16, (%0)"  :: "r"(s32 + copied + 4*elems_vreg4));
          if (big_chunks4 > 5)  asm volatile("vle32.v v20, (%0)"  :: "r"(s32 + copied + 5*elems_vreg4));
          if (big_chunks4 > 6)  asm volatile("vle32.v v24, (%0)"  :: "r"(s32 + copied + 6*elems_vreg4));
          if (big_chunks4 > 7)  asm volatile("vle32.v v28, (%0)"  :: "r"(s32 + copied + 7*elems_vreg4));

          // pipeline stores
          if (big_chunks4 > 0)  asm volatile("vse32.v v0,  (%0)"  :: "r"(d32 + copied + 0*elems_vreg4));
          if (big_chunks4 > 1)  asm volatile("vse32.v v4,  (%0)"  :: "r"(d32 + copied + 1*elems_vreg4));
          if (big_chunks4 > 2)  asm volatile("vse32.v v8,  (%0)"  :: "r"(d32 + copied + 2*elems_vreg4));
          if (big_chunks4 > 3)  asm volatile("vse32.v v12, (%0)"  :: "r"(d32 + copied + 3*elems_vreg4));
          if (big_chunks4 > 4)  asm volatile("vse32.v v16, (%0)"  :: "r"(d32 + copied + 4*elems_vreg4));
          if (big_chunks4 > 5)  asm volatile("vse32.v v20, (%0)"  :: "r"(d32 + copied + 5*elems_vreg4));
          if (big_chunks4 > 6)  asm volatile("vse32.v v24, (%0)"  :: "r"(d32 + copied + 6*elems_vreg4));
          if (big_chunks4 > 7)  asm volatile("vse32.v v28, (%0)"  :: "r"(d32 + copied + 7*elems_vreg4));

          copied += big_chunk_w4;
        }
      }
    }

    // === 3) Medium chunks ≥4 words with a single vreg ===
    {
      const size_t elems_vreg4 = (VLEN_BITS * 4) / (8 * word_size); // =64
      while (word_count - copied >= 4) {
        size_t rem = word_count - copied;
        size_t avl = rem > elems_vreg4 ? elems_vreg4
                                       : (rem & ~((size_t)3));
        if (!avl) break;
        asm volatile("vsetvli %0, %1, e32, m4, ta, ma"
                     : "=r"(vl) : "r"(avl));
        asm volatile("vle32.v v0, (%0)" :: "r"(s32 + copied));
        asm volatile("vse32.v v0, (%0)" :: "r"(d32 + copied));
        copied += avl;
      }
    }

    // === 4) Inline‐asm unrolled word‐tail (0–3 words) ===
    {
      size_t word_tail = word_count - copied;
      switch (word_tail) {
        case 3:
          asm volatile(
            "lw t0,  0(%[s])\n"
            "lw t1,  4(%[s])\n"
            "lw t2,  8(%[s])\n"
            "sw t0,  0(%[d])\n"
            "sw t1,  4(%[d])\n"
            "sw t2,  8(%[d])\n"
            :
            : [s]"r"(s32 + copied), [d]"r"(d32 + copied)
            : "t0","t1","t2","memory"
          );
          copied += 3;
          break;
        case 2:
          asm volatile(
            "lw t0, 0(%[s])\n"
            "lw t1, 4(%[s])\n"
            "sw t0, 0(%[d])\n"
            "sw t1, 4(%[d])\n"
            :
            : [s]"r"(s32 + copied), [d]"r"(d32 + copied)
            : "t0","t1","memory"
          );
          copied += 2;
          break;
        case 1:
          asm volatile(
            "lw t0, 0(%[s])\n"
            "sw t0, 0(%[d])\n"
            :
            : [s]"r"(s32 + copied), [d]"r"(d32 + copied)
            : "t0","memory"
          );
          copied += 1;
          break;
        default:
          break;
      }
    }

    // === 5) Inline‐asm unrolled byte‐tail (0–3 bytes) ===
    {
      uint8_t*       d8        = (uint8_t*)(d32 + copied);
      const uint8_t* s8        = (const uint8_t*)(s32 + copied);
      size_t         byte_tail = len_bytes - word_count * word_size;
      switch (byte_tail) {
        case 3:
          asm volatile(
            "lb t0, 0(%[s])\n"
            "lb t1, 1(%[s])\n"
            "lb t2, 2(%[s])\n"
            "sb t0, 0(%[d])\n"
            "sb t1, 1(%[d])\n"
            "sb t2, 2(%[d])\n"
            :
            : [s]"r"(s8), [d]"r"(d8)
            : "t0","t1","t2","memory"
          );
          break;
        case 2:
          asm volatile(
            "lb t0, 0(%[s])\n"
            "lb t1, 1(%[s])\n"
            "sb t0, 0(%[d])\n"
            "sb t1, 1(%[d])\n"
            :
            : [s]"r"(s8), [d]"r"(d8)
            : "t0","t1","memory"
          );
          break;
        case 1:
          asm volatile(
            "lb t0, 0(%[s])\n"
            "sb t0, 0(%[d])\n"
            :
            : [s]"r"(s8), [d]"r"(d8)
            : "t0","memory"
          );
          break;
        default:
          break;
      }
    }
}



static void __attribute__((noinline)) vector_memcpy32_1360B_opt_v512(void* dst,
                                                     const void* src) {
  uint32_t* d32 = (uint32_t*)dst;
  const uint32_t* s32 = (const uint32_t*)src;

  const size_t word_size       = sizeof(uint32_t);
  const size_t VLEN_BITS       = 512;
  const size_t M               = 8;
  const size_t elems_per_vreg  = (VLEN_BITS * M) / (8 * word_size); // 4096/32 = 128
  const size_t big_regs        = 2;                                 // v0,8,16,24, only use v0,8
  const size_t big_chunk_words = elems_per_vreg * big_regs;         // 128*4 = 512 words
  const size_t body_len_bytes  = 1350; // 1350 bytes payload
  const size_t header_len_bytes = 10;  // 10 bytes header
  const size_t len_bytes = body_len_bytes + header_len_bytes; // 1360 bytes total
  size_t vl, avl;

  size_t word_count = len_bytes / word_size;

  // Load
  // 1. Big unrolled chunks, multiple of 1024 bytes
  avl = 128; // load 128 words, 512 bytes per vle, 1024 bytes in total
  asm volatile("vsetvli %0, %1, e32, m8, ta, ma" : "=r"(vl) : "r"(avl));

  // DEBUG_PRINTF_LOCK_ACQUIRE(&printf_lock);
  // DEBUG_PRINTF("[core %u][vector_memcpy32_1360B_opt vec_big] vl = %d, avl = %d, copied = %d, word_count = %d, copied_byte_count = %d/%d\n", 
  //     snrt_cluster_core_idx(),
  //     vl, avl, copied, word_count, copied * word_size, len_bytes);
  // DEBUG_PRINTF_LOCK_RELEASE(&printf_lock);

  asm volatile("vle32.v v0,  (%0)" :: "r"(s32 + 0*elems_per_vreg));
  asm volatile("vle32.v v8,  (%0)" :: "r"(s32 + 1*elems_per_vreg));

  // 2. Medium smaller vector chunks, rest 1350 + 10 - 1024 = 336 bytes
  avl = 84; // load 84 words, 336 bytes
  asm volatile("vsetvli %0, %1, e32, m8, ta, ma" : "=r"(vl) : "r"(avl));
  asm volatile("vle32.v v16, (%0)" :: "r"(s32 + 2*elems_per_vreg));

  // Store
  avl = 84; // store 84 words, 336 bytes
  asm volatile("vsetvli %0, %1, e32, m8, ta, ma" : "=r"(vl) : "r"(avl));
  asm volatile("vse32.v v16, (%0)" :: "r"(d32 + 2*elems_per_vreg));

  avl = 128; // store 128 words, 512 bytes per vle, 1024 bytes in total
  asm volatile("vsetvli %0, %1, e32, m8, ta, ma" : "=r"(vl) : "r"(avl));
  asm volatile("vse32.v v0,  (%0)" :: "r"(d32 + 0*elems_per_vreg));
  asm volatile("vse32.v v8,  (%0)" :: "r"(d32 + 1*elems_per_vreg));
}


static void __attribute__((noinline)) vector_memcpy32_1360B_opt_with_header_v512(void* dst,
                                                     const void* src,
                                                     uint32_t SN) {
  uint32_t* d32 = (uint32_t*)dst;
  const uint32_t* s32 = (const uint32_t*)src + 1; // skip the first word (a padding), as it will be replaced by SN

  const size_t word_size       = sizeof(uint32_t);
  const size_t VLEN_BITS       = 512;
  const size_t M               = 8;
  const size_t elems_per_vreg  = (VLEN_BITS * M) / (8 * word_size); // 4096/32 = 128
  const size_t big_regs        = 2;                                 // v0,8,16,24, only use v0,8
  const size_t big_chunk_words = elems_per_vreg * big_regs;         // 128*4 = 512 words
  const size_t body_len_bytes  = 1350; // 1350 bytes payload
  const size_t header_len_bytes = 10;  // 10 bytes header
  const size_t len_bytes = body_len_bytes + header_len_bytes; // 1360 bytes total
  size_t vl, avl;

  size_t word_count = len_bytes / word_size;

  // DEBUG_PRINTF_LOCK_ACQUIRE(&printf_lock);
  // DEBUG_PRINTF("[core %u][vector_memcpy32_1360B_opt vec_big] vl = %d, avl = %d, copied = %d, word_count = %d, copied_byte_count = %d/%d\n",
  //     snrt_cluster_core_idx(),
  //     vl, avl, copied, word_count, copied * word_size, len_bytes);
  // DEBUG_PRINTF_LOCK_RELEASE(&printf_lock);

  // Load
  // 1. Medium smaller vector chunks, leading 336 bytes
  avl = 84; // load 84 words, 336 bytes
  asm volatile("vsetvli %0, %1, e32, m8, ta, ma" : "=r"(vl) : "r"(avl));
  asm volatile("vle32.v v16, (%0)" :: "r"(s32));

  // 2. Big unrolled chunks, rest 1024 bytes
  avl = 128; // load 128 words, 512 bytes per vle, 1024 bytes in total
  asm volatile("vsetvli %0, %1, e32, m8, ta, ma" : "=r"(vl) : "r"(avl));

  // the 84 is the first 84 bytes, the 4 byte is to overlap that part with the first load,
  // so that we can right shift the first load with 1 word (4 bytes) to add RLC header
  asm volatile("vle32.v v0,  (%0)" :: "r"(s32 + 84 -1 + 0*elems_per_vreg));
  asm volatile("vle32.v v8,  (%0)" :: "r"(s32 + 84 -1 + 1*elems_per_vreg));

  // Add header
  // 3. Right shift the first load by 1 word (4 bytes) to add RLC header
  // and 4. put the SN in element 0, in one vslide1up. vmv.s.x must not be used: Spatz decodes it
  // as a slide up by rs1 (no insert), so it wrote word SN of the PDU instead of word 0.
  asm volatile("vslide1up.vx v24, v16, %0" :: "r"(SN));
  // asm volatile("vor.vv v16, v16, v24"); // bitwise OR, put the SN as the header

  // DEBUG_PRINTF_LOCK_ACQUIRE(&printf_lock);
  // DEBUG_PRINTF("[core %u][vector_memcpy32_1360B_opt vec_big] SN = %d\n",
  //     snrt_cluster_core_idx(),
  //     SN);
  // DEBUG_PRINTF_LOCK_RELEASE(&printf_lock);

  // Store
  // 5. Medium smaller vector chunks, leading 336 bytes
  avl = 84; // store 84 words, 336 bytes
  asm volatile("vsetvli %0, %1, e32, m8, ta, ma" : "=r"(vl) : "r"(avl));
  asm volatile("vse32.v v24, (%0)" :: "r"(d32));

  // 6. Big unrolled chunks, rest 1024 bytes
  avl = 128; // store 128 words, 512 bytes per vle, 1024 bytes in total
  asm volatile("vsetvli %0, %1, e32, m8, ta, ma" : "=r"(vl) : "r"(avl));
  // no need to left shift 1 word here, as we already right shifted the first load
  asm volatile("vse32.v v0,  (%0)" :: "r"(d32 + 84 + 0*elems_per_vreg));
  asm volatile("vse32.v v8,  (%0)" :: "r"(d32 + 84 + 1*elems_per_vreg));
}

/* Public copies. The tuned routines above assume VLEN = 512 (VLMAX 128 at e32/m8): true on
   single-thread builds and for a dual-thread hart that holds the Spatz lock, and they stay the
   exact baseline there. A dual-thread hart without the lock has half the VRF and takes the
   VLMAX-strided copies instead. */
#define RLC_FULL_VLEN() (vlmax_e32m8() == 128)

void __attribute__((noinline)) vector_memcpy32_m4_opt(void* dst, const void* src, size_t len_bytes) {
  if (RLC_FULL_VLEN()) vector_memcpy32_m4_opt_v512(dst, src, len_bytes);
  else vector_memcpy32_vla(dst, src, len_bytes);
}

void __attribute__((noinline)) vector_memcpy32_m8_opt(void* dst, const void* src, size_t len_bytes) {
  if (RLC_FULL_VLEN()) vector_memcpy32_m8_opt_v512(dst, src, len_bytes);
  else vector_memcpy32_vla(dst, src, len_bytes);
}

void __attribute__((noinline))
vector_memcpy32_m4_general_opt(void* dst, const void* src, size_t len_bytes) {
  if (RLC_FULL_VLEN()) vector_memcpy32_m4_general_opt_v512(dst, src, len_bytes);
  else vector_memcpy32_vla(dst, src, len_bytes);
}

void __attribute__((noinline))
vector_memcpy32_m8_m4_general_opt(void* dst, const void* src, size_t len_bytes) {
  if (RLC_FULL_VLEN()) vector_memcpy32_m8_m4_general_opt_v512(dst, src, len_bytes);
  else vector_memcpy32_vla(dst, src, len_bytes);
}

/* One 1360 B PDU (10 B header + 1350 B payload, 340 words). */
void __attribute__((noinline)) vector_memcpy32_1360B_opt(void* dst, const void* src) {
  if (RLC_FULL_VLEN()) vector_memcpy32_1360B_opt_v512(dst, src);
  else vector_copy32_vla((uint32_t*)dst, (const uint32_t*)src, 340);
}

/* One 1360 B PDU whose first word (padding in the source) becomes the RLC SN. Half-VRF path: the
   SN by a one-element vector store, words 1..339 by the vector copy, so every word is written
   once and only by this hart's vector stores. */
void __attribute__((noinline)) vector_memcpy32_1360B_opt_with_header(void* dst, const void* src,
                                                                     uint32_t SN) {
  if (RLC_FULL_VLEN()) {
    vector_memcpy32_1360B_opt_with_header_v512(dst, src, SN);
    return;
  }
  uint32_t* d32 = (uint32_t*)dst;
  asm volatile("vsetvli zero, %0, e32, m8, ta, ma" :: "r"(1));
  asm volatile("vmv.v.x v16, %0" :: "r"(SN));
  asm volatile("vse32.v v16, (%0)" :: "r"(d32) : "memory");
  vector_copy32_vla(d32 + 1, (const uint32_t*)src + 1, 339);
}
