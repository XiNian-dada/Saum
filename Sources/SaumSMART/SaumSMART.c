#include "SaumSMART.h"
#include <IOKit/storage/ata/ATASMARTLib.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <string.h>

static void **copyInterface(io_service_t service, CFUUIDRef client, CFUUIDRef interfaceID) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(service, client, kIOCFPlugInInterfaceID, &plugin, &score) != kIOReturnSuccess || !plugin) {
        return NULL;
    }
    void **interface = NULL;
    HRESULT result = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(interfaceID), (LPVOID *)&interface);
    (*plugin)->Release(plugin);
    return result == S_OK ? interface : NULL;
}

bool SaumReadNVMeLog(io_service_t service, uint8_t *log, size_t length) {
    NVMeSMARTData data = {0};
    if (!log || length != sizeof(data)) return false;
    IONVMeSMARTInterface **nvme = (IONVMeSMARTInterface **)copyInterface(
        service, kIONVMeSMARTUserClientTypeID, kIONVMeSMARTInterfaceID);
    if (!nvme) return false;
    IOReturn result = (*nvme)->SMARTReadData(nvme, &data);
    (*nvme)->Release(nvme);
    if (result != kIOReturnSuccess) return false;
    memcpy(log, &data, sizeof(data));
    return true;
}

bool SaumReadATAStatus(io_service_t service, bool *exceeded) {
    if (!exceeded) return false;
    IOATASMARTInterface **ata = (IOATASMARTInterface **)copyInterface(
        service, kIOATASMARTUserClientTypeID, kIOATASMARTInterfaceID);
    if (!ata) return false;
    Boolean threshold = false;
    IOReturn result = (*ata)->SMARTReturnStatus(ata, &threshold);
    (*ata)->Release(ata);
    if (result != kIOReturnSuccess) return false;
    *exceeded = threshold;
    return true;
}
