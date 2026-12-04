#include "CPUTemperature.h"
#include <IOKit/IOKitLib.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <string.h>
#include <sys/sysctl.h>

// AppleSMC user-client key request (selector 2).
typedef struct {
    uint32_t key;
    uint8_t version[6];
    uint16_t padding;
    uint32_t powerLimit[4];
    struct { uint32_t size, type; uint8_t attributes; } info;
    uint8_t result, status, command;
    uint32_t index;
    uint8_t bytes[32];
} SMCRequest;
_Static_assert(sizeof(SMCRequest) == 80, "SMC request layout");

static bool callSMC(io_connect_t connection, SMCRequest *input, SMCRequest *output) {
    size_t size = sizeof(*output);
    return IOConnectCallStructMethod(connection, 2, input, sizeof(*input), output, &size)
        == KERN_SUCCESS && size == sizeof(*output) && output->result == 0;
}

static double readKey(io_connect_t connection, SMCRequest input) {
    SMCRequest output = {0};
    if (!callSMC(connection, &input, &output)) return NAN;
    if (input.info.type == 'flt ' && input.info.size == 4) {
        float value;
        memcpy(&value, output.bytes, sizeof(value));
        return value;
    }
    if (input.info.type == 'sp78' && input.info.size == 2)
        return (int16_t)((output.bytes[0] << 8) | output.bytes[1]) / 256.0;
    return NAN;
}

// CPU zone maps: https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift
static const char *cpuKeys(void) {
    char brand[128] = {0};
    size_t size = sizeof(brand);
    if (sysctlbyname("machdep.cpu.brand_string", brand, &size, NULL, 0)) return "";
    if (strstr(brand, "Intel")) return "TC0P TC0D";
    char family[32] = {0};
    if (sscanf(brand, "Apple %31s", family) != 1) return "";
    if (!strcmp(family,"M1")) return "Tp09 Tp0T Tp01 Tp05 Tp0D Tp0H Tp0L Tp0P Tp0X Tp0b";
    if (!strcmp(family,"M2")) return "Tp1h Tp1t Tp1p Tp1l Tp01 Tp05 Tp09 Tp0D Tp0X Tp0b Tp0f Tp0j";
    if (!strcmp(family,"M3")) return "Te05 Te0L Te0P Te0S Tf04 Tf09 Tf0A Tf0B Tf0D Tf0E Tf44 Tf49 Tf4A Tf4B Tf4D Tf4E";
    if (!strcmp(family,"M4")) return "Te05 Te0S Te09 Te0H Tp01 Tp05 Tp09 Tp0D Tp0V Tp0Y Tp0b Tp0e";
    if (!strcmp(family,"M5")) return "Tp00 Tp04 Tp08 Tp0C Tp0G Tp0K Tp0O Tp0R Tp0U Tp0X Tp0a Tp0d Tp0g Tp0j Tp0m Tp0p Tp0u Tp0y";
    return "";
}

// Cache key identifiers and their wire formats only. All temperatures are read live.
struct CoolerTemperatureReader {
    io_connect_t connection;
    SMCRequest sensors[32];
    size_t sensorCount;
    time_t nextDiscovery;
};

CoolerTemperatureReader *coolerTemperatureReaderCreate(void) {
    return calloc(1, sizeof(CoolerTemperatureReader));
}

static void closeConnection(CoolerTemperatureReader *reader) {
    if (reader->connection) IOServiceClose(reader->connection);
    reader->connection = IO_OBJECT_NULL;
    reader->sensorCount = 0;
    reader->nextDiscovery = 0;
}

void coolerTemperatureReaderDestroy(CoolerTemperatureReader *reader) {
    if (!reader) return;
    closeConnection(reader);
    free(reader);
}

static bool discoverSensors(CoolerTemperatureReader *reader) {
    bool complete = true;
    const char *keys = cpuKeys();
    reader->sensorCount = 0;
    while (*keys && reader->sensorCount < sizeof(reader->sensors) / sizeof(reader->sensors[0])) {
        uint32_t code = 0;
        for (int i = 0; i < 4; i++) code = (code << 8) | (uint8_t)keys[i];
        SMCRequest input = {.key = code, .command = 9}, output = {0};
        if (callSMC(reader->connection, &input, &output)) {
            input.info = output.info;
            input.command = 5;
            reader->sensors[reader->sensorCount++] = input;
        } else if (output.result != 0x84) {
            // Only a missing key is safe to skip until the next discovery pass.
            complete = false;
        }
        keys += 4;
        if (*keys) keys++;
    }
    return complete;
}

static io_connect_t openConnection(void) {
    io_service_t smc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!smc) return IO_OBJECT_NULL;
    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(smc, mach_task_self(), 0, &connection);
    IOObjectRelease(smc);
    return result == KERN_SUCCESS ? connection : IO_OBJECT_NULL;
}

double coolerCPUTemperature(CoolerTemperatureReader *reader) {
    if (!reader) return NAN;
    if (!reader->connection) reader->connection = openConnection();
    if (!reader->connection) return NAN;

    time_t now = (time_t)(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1000000000);
    if (reader->sensorCount == 0 || now >= reader->nextDiscovery) {
        reader->nextDiscovery = discoverSensors(reader) ? now + 60 : 0;
    }
    double highest = NAN;
    for (size_t i = 0; i < reader->sensorCount; i++) {
        double value = readKey(reader->connection, reader->sensors[i]);
        if (value > 0 && value <= 125) highest = fmax(highest, value);
    }
    if (!isfinite(highest)) closeConnection(reader);
    return highest;
}
