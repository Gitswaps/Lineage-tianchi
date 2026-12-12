/*
 * Minimal power HAL shim for yukon on Lineage 19.1 (legacy cm-13 sources).
 */
#define LOG_TAG "YukonPowerHAL"

#include <errno.h>
#include <string.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <fcntl.h>

#include <log/log.h>
#include <hardware/power.h>

static void power_init(struct power_module *module)
{
    (void)module;
    ALOGI("Yukon simple power HAL init");
}

static void power_set_interactive(struct power_module *module, int on)
{
    (void)module;
    (void)on;
}

static void power_hint(struct power_module *module, power_hint_t hint, void *data)
{
    (void)module;
    (void)hint;
    (void)data;
}

static void set_feature(struct power_module *module, feature_t feature, int state)
{
    (void)module;
    (void)feature;
    (void)state;
}

static struct hw_module_methods_t power_module_methods = {
    .open = NULL,
};

struct power_module HAL_MODULE_INFO_SYM = {
    .common = {
        .tag = HARDWARE_MODULE_TAG,
        .module_api_version = POWER_MODULE_API_VERSION_0_3,
        .hal_api_version = HARDWARE_HAL_API_VERSION,
        .id = POWER_HARDWARE_MODULE_ID,
        .name = "Yukon Power HAL",
        .author = "Lineage build (shim)",
        .methods = &power_module_methods,
    },
    .init = power_init,
    .powerHint = power_hint,
    .setInteractive = power_set_interactive,
    .setFeature = set_feature,
};
