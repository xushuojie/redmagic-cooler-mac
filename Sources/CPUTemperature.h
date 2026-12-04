#pragma once

typedef struct CoolerTemperatureReader CoolerTemperatureReader;

// One reader per sampling session. Its caller serializes reads.
CoolerTemperatureReader *coolerTemperatureReaderCreate(void);
void coolerTemperatureReaderDestroy(CoolerTemperatureReader *reader);
// Highest live CPU thermal-zone reading in Celsius, or NAN if unavailable.
double coolerCPUTemperature(CoolerTemperatureReader *reader);
