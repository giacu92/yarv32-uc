/* Empty on purpose. The only toolchain on this machine is a glibc one built
 * for ilp32d, whose <gnu/stubs.h> includes the stubs file of the selected
 * ABI; the soft-float ilp32 variant is not installed. vm.c and string.c use
 * <string.h> / <stdio.h> for declarations only (the v environment links no
 * libc -- string.c is upstream's own), so an empty stubs list is correct. */
