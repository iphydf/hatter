/*
 * Write to the system log. Define LOG_TAG before including this file.
 */

#pragma once

#include <dispatch/dispatch.h>
#include <os/log.h>

static inline os_log_t hatter_log(void)
{
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("me.jappie.hatter", LOG_TAG); });
    return log;
}

#define LOGI(...) os_log_info(hatter_log(), __VA_ARGS__)
#define LOGE(...) os_log_error(hatter_log(), __VA_ARGS__)
