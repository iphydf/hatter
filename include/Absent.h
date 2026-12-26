#ifndef ABSENT_H
#define ABSENT_H

#include <stdint.h>

/* Make every bridge tell the app that the platform doesn't have its feature.
 * Platforms call this first and then register the features they have.
 * Otherwise, apps would get the answers that the stubs make up for tests.
 * granted: a bit for each PERMISSION_* that apps have without asking. */
void hatter_register_absent(uint32_t granted);

#endif /* ABSENT_H */
