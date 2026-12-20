#pragma once

#include <IOKit/IOKitLib.h>
#include <stdbool.h>

// Borrow the storage service. Neither operation changes SMART settings or starts a self-test.
bool SaumReadNVMeLog(io_service_t service, uint8_t *log, size_t length);
bool SaumReadATAStatus(io_service_t service, bool *exceeded);
