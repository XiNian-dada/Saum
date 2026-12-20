#include "SaumSMART.h"
#include <IOKit/storage/ata/ATASMARTLib.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <string.h>

// The plug-in owns the user client. Stop it after the last SMART call so the next refresh can reopen it.
static IOCFPlugInInterface **openSMART(io_service_t service, CFUUIDRef client, CFUUIDRef interfaceID, LPVOID *interface) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(service, client, kIOCFPlugInInterfaceID, &plugin, &score) != kIOReturnSuccess || !plugin) {
        return NULL;
    }
    if ((*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(interfaceID), interface) != S_OK || !*interface) {
        IODestroyPlugInInterface(plugin);
        return NULL;
    }
    return plugin;
}

bool SaumReadNVMeLog(io_service_t service, uint8_t *log, size_t length) {
    NVMeSMARTData data = {0};
    if (!log || length != sizeof(data)) return false;
    LPVOID interface = NULL;
    IOCFPlugInInterface **plugin = openSMART(service, kIONVMeSMARTUserClientTypeID, kIONVMeSMARTInterfaceID, &interface);
    if (!plugin) return false;
    IONVMeSMARTInterface **nvme = interface;
    IOReturn result = (*nvme)->SMARTReadData(nvme, &data);
    (*nvme)->Release(nvme);
    IODestroyPlugInInterface(plugin);
    if (result != kIOReturnSuccess) return false;
    memcpy(log, &data, sizeof(data));
    return true;
}

bool SaumReadATAStatus(io_service_t service, bool *exceeded) {
    if (!exceeded) return false;
    LPVOID interface = NULL;
    IOCFPlugInInterface **plugin = openSMART(service, kIOATASMARTUserClientTypeID, kIOATASMARTInterfaceID, &interface);
    if (!plugin) return false;
    IOATASMARTInterface **ata = interface;
    Boolean threshold = false;
    IOReturn result = (*ata)->SMARTReturnStatus(ata, &threshold);
    (*ata)->Release(ata);
    IODestroyPlugInInterface(plugin);
    if (result != kIOReturnSuccess) return false;
    *exceeded = threshold;
    return true;
}
