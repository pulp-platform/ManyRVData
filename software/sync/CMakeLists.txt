# Copyright 2025 ETH Zurich and University of Bologna.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

add_spatz_test_zeroParam(spin-lock spin-lock/main.c)
add_spatz_test_zeroParam(mcs-lock mcs-lock/main.c)
add_spatz_test_zeroParam(partial_barrier partial_barrier/main.c)# SOCMIPO
add_spatz_test_zeroParam(multi_barrier multi_barrier/main.c)
add_spatz_test_zeroParam(spatz-lock-handoff spatz-lock-handoff/main.c)
add_spatz_test_zeroParam(false-sharing false-sharing/main.c)
add_spatz_test_zeroParam(lrsc-forward-progress lrsc-forward-progress/main.c)

# Lock/AMO stress: all 8 harts of tile 0, and only the two harts of CC 0 (dual builds).
add_spatz_test_zeroParam(amo-pair-stress amo-pair-stress/main.c)
add_snitch_test(amo-pair-stress_H2 amo-pair-stress/main.c)
target_link_libraries(${SNITCH_TEST_BIN_PREFIX}${SNITCH_TEST_PREFIX}amo-pair-stress_H2 benchmark ${SNITCH_RUNTIME})
target_compile_definitions(${SNITCH_TEST_BIN_PREFIX}${SNITCH_TEST_PREFIX}amo-pair-stress_H2 PUBLIC AMO_HARTS=2)
