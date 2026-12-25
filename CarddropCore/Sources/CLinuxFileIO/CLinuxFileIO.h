// Expose O_DIRECT and renameat2 to Swift.
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
