#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <math.h>
#import <stdio.h>
#include <stdlib.h>
#include <stdint.h>

// MediaRemote has no public macOS client-query API. Resolve its private symbols at runtime so
// the app can fall back cleanly if a future macOS release removes or changes them.
typedef void (*GetNowPlayingApplicationPIDFunction)(dispatch_queue_t, void (^)(int32_t));
typedef void (*GetClientsFunction)(dispatch_queue_t, void (^)(NSArray *));
typedef int32_t (*ClientProcessIdentifierFunction)(id);
typedef CFStringRef (*ClientBundleIdentifierFunction)(id);
typedef void (*GetClientInfoFunction)(id, id, int32_t, dispatch_queue_t, void (^)(NSDictionary *));

static NSDictionary *responseWithStatus(NSString *status) {
    return @{ @"status": status };
}

static NSDictionary *requestNowPlayingInfo(pid_t expectedPID) {
    void *framework = dlopen(
        "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
        RTLD_NOW | RTLD_LOCAL
    );
    if (!framework) return responseWithStatus(@"unavailable");

    GetNowPlayingApplicationPIDFunction getActivePID = (GetNowPlayingApplicationPIDFunction)dlsym(
        framework, "MRMediaRemoteGetNowPlayingApplicationPID"
    );
    GetClientsFunction getClients = (GetClientsFunction)dlsym(framework, "MRMediaRemoteGetNowPlayingClients");
    ClientProcessIdentifierFunction getPID = (ClientProcessIdentifierFunction)dlsym(framework, "MRNowPlayingClientGetProcessIdentifier");
    ClientBundleIdentifierFunction getBundle = (ClientBundleIdentifierFunction)dlsym(framework, "MRNowPlayingClientGetBundleIdentifier");
    GetClientInfoFunction getInfo = (GetClientInfoFunction)dlsym(framework, "MRMediaRemoteGetNowPlayingInfoForClient");
    // Fail closed if the current player cannot be confirmed; a stale QQ session must not
    // override another app that has since become the active Now Playing client.
    if (!getActivePID || !getClients || !getPID || !getBundle || !getInfo) {
        return responseWithStatus(@"unavailable");
    }

    dispatch_semaphore_t activePIDReady = dispatch_semaphore_create(0);
    __block int32_t activePID = 0;
    getActivePID(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(int32_t result) {
        activePID = result;
        dispatch_semaphore_signal(activePIDReady);
    });
    if (dispatch_semaphore_wait(activePIDReady, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) != 0) {
        return responseWithStatus(@"unavailable");
    }
    if (activePID != expectedPID) return responseWithStatus(@"inactive");

    dispatch_semaphore_t clientsReady = dispatch_semaphore_create(0);
    __block NSArray *clients = @[];
    getClients(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(NSArray *result) {
        clients = result ?: @[];
        dispatch_semaphore_signal(clientsReady);
    });
    if (dispatch_semaphore_wait(clientsReady, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) != 0) {
        return responseWithStatus(@"unavailable");
    }

    for (id client in clients) {
        CFStringRef clientBundle = getBundle(client);
        if (getPID(client) != expectedPID || !clientBundle) continue;
        if (![(__bridge NSString *)clientBundle isEqualToString:@"com.tencent.QQMusicMac"]) continue;

        dispatch_semaphore_t infoReady = dispatch_semaphore_create(0);
        __block NSDictionary *info = nil;
        getInfo(client, nil, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(NSDictionary *result) {
            info = result;
            dispatch_semaphore_signal(infoReady);
        });
        if (dispatch_semaphore_wait(infoReady, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) != 0 || !info) {
            return responseWithStatus(@"unavailable");
        }

        id title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
        id artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
        if (![title isKindOfClass:NSString.class] || ![artist isKindOfClass:NSString.class]) {
            return responseWithStatus(@"unavailable");
        }

        id rawTimestamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
        double timestamp = [NSDate date].timeIntervalSince1970;
        if ([rawTimestamp isKindOfClass:NSDate.class]) {
            timestamp = [(NSDate *)rawTimestamp timeIntervalSince1970];
        } else if ([rawTimestamp isKindOfClass:NSNumber.class]) {
            timestamp = [(NSNumber *)rawTimestamp doubleValue];
            if (timestamp > 100000000000000.0) timestamp /= 1000000.0;
            else if (timestamp > 100000000000.0) timestamp /= 1000.0;
        }

        id album = info[@"kMRMediaRemoteNowPlayingInfoAlbum"];
        id duration = info[@"kMRMediaRemoteNowPlayingInfoDuration"];
        id elapsed = info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"];
        id rate = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
        NSDictionary *snapshot = @{
            @"bundleIdentifier": @"com.tencent.QQMusicMac",
            @"processIdentifier": @(expectedPID),
            @"title": title,
            @"artist": artist,
            @"album": [album isKindOfClass:NSString.class] ? album : @"",
            @"duration": [duration isKindOfClass:NSNumber.class] ? duration : @0,
            @"elapsedTime": [elapsed isKindOfClass:NSNumber.class] ? elapsed : @0,
            @"playbackRate": [rate isKindOfClass:NSNumber.class] ? rate : @0,
            @"timestamp": @(isfinite(timestamp) && timestamp > 0 ? timestamp : [NSDate date].timeIntervalSince1970)
        };
        return @{ @"status": @"available", @"snapshot": snapshot };
    }
    return responseWithStatus(@"unavailable");
}

/// Entry point loaded into the system Perl host. The helper deliberately handles one bounded query
/// per process; the parent calls it only for an active windowless QQ session and enforces a timeout.
void saum_mediaremote_read_qq(void) {
    @autoreleasepool {
        const char *rawPID = getenv("SAUM_QQ_PROCESS_ID");
        char *end = NULL;
        long parsedPID = rawPID ? strtol(rawPID, &end, 10) : 0;
        NSDictionary *payload = responseWithStatus(@"unavailable");
        if (rawPID && end && *end == '\0' && parsedPID > 0 && parsedPID <= INT32_MAX) {
            payload = requestNowPlayingInfo((pid_t)parsedPID);
        }
        NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
        if (json) fwrite(json.bytes, 1, json.length, stdout);
        fputc('\n', stdout);
    }
}
