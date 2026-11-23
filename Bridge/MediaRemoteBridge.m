// MediaRemoteBridge: a tiny dylib that /usr/bin/perl loads to talk to the
// private MediaRemote framework on Dynamic Lake's behalf.
//
// PRIVATE API RISK: since macOS 15.4, MediaRemote only answers processes with
// Apple's entitlements. /usr/bin/perl is an Apple platform binary, so code it
// loads gets answers. This is the approach used by the open-source
// mediaremote-adapter. Apple can close this at any time; the app then falls
// back to AppleScript for Music and Spotify.
//
// Protocol:
//   stdout: one JSON object per line.
//           {"type":"np", ...} when anything changes, {"type":"none"} when idle.
//   stdin:  one command per line: play | pause | toggle | next | prev |
//           seek <seconds> | shuffle <0-3> | repeat <0-3> | refresh
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <CommonCrypto/CommonDigest.h>

typedef void (*GetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*GetPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*GetClientFn)(dispatch_queue_t, void (^)(id));
typedef CFStringRef (*ClientStringFn)(id);
typedef void (*RegisterFn)(dispatch_queue_t);
typedef Boolean (*SendCommandFn)(int, CFDictionaryRef);
typedef void (*SetDoubleFn)(double);
typedef void (*SetIntFn)(int);

static GetInfoFn MRGetInfo;
static GetPlayingFn MRGetPlaying;
static GetClientFn MRGetClient;
static ClientStringFn MRClientBundleID;
static ClientStringFn MRClientParentBundleID;
static RegisterFn MRRegister;
static SendCommandFn MRSendCommand;
static SetDoubleFn MRSetElapsed;
static SetIntFn MRSetShuffle;
static SetIntFn MRSetRepeat;

static dispatch_queue_t gQueue;
static NSString *gLastArtHash;
static NSString *gLastLine;
static BOOL gPending;

static void emit(NSDictionary *obj) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    if (!data) return;
    NSString *line = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if ([line isEqualToString:gLastLine]) return;  // nothing changed
    gLastLine = line;
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static NSString *sha1(NSData *data) {
    unsigned char d[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, d);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < 8; i++) [s appendFormat:@"%02x", d[i]];
    return s;
}

static id val(NSDictionary *info, NSString *key) {
    id v = info[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:key]];
    return v == [NSNull null] ? nil : v;
}

static void fetch(void) {
    MRGetClient(gQueue, ^(id client) {
        NSString *bundle = nil;
        if (client) {
            if (MRClientParentBundleID) bundle = (__bridge NSString *)MRClientParentBundleID(client);
            if (!bundle.length && MRClientBundleID) bundle = (__bridge NSString *)MRClientBundleID(client);
        }
        MRGetPlaying(gQueue, ^(Boolean playing) {
            MRGetInfo(gQueue, ^(CFDictionaryRef ref) {
                NSDictionary *info = (__bridge NSDictionary *)ref;
                NSString *title = val(info, @"Title");
                if (!info || !title.length) {
                    gLastArtHash = nil;
                    emit(@{@"type": @"none"});
                    return;
                }
                NSMutableDictionary *o = [NSMutableDictionary dictionary];
                o[@"type"] = @"np";
                o[@"playing"] = @(playing ? YES : NO);
                o[@"title"] = title;
                o[@"artist"] = val(info, @"Artist") ?: @"";
                o[@"album"] = val(info, @"Album") ?: @"";
                o[@"bundle"] = bundle ?: @"";
                NSNumber *duration = val(info, @"Duration");
                NSNumber *elapsed = val(info, @"ElapsedTime");
                NSNumber *rate = val(info, @"PlaybackRate");
                NSDate *stamp = val(info, @"Timestamp");
                if (duration) o[@"duration"] = duration;
                if (elapsed) o[@"elapsed"] = elapsed;
                if (rate) o[@"rate"] = rate;
                if ([stamp isKindOfClass:[NSDate class]]) o[@"timestamp"] = @(stamp.timeIntervalSince1970);
                NSNumber *shuffle = val(info, @"ShuffleMode");
                NSNumber *repeat = val(info, @"RepeatMode");
                if (shuffle) o[@"shuffle"] = shuffle;
                if (repeat) o[@"repeat"] = repeat;

                NSData *art = val(info, @"ArtworkData");
                if ([art isKindOfClass:[NSData class]] && art.length) {
                    NSString *hash = sha1(art);
                    o[@"artHash"] = hash;
                    // Artwork travels only when it changes (it can be ~1 MB).
                    if (![hash isEqualToString:gLastArtHash]) {
                        gLastArtHash = hash;
                        gLastLine = nil;
                        o[@"art"] = [art base64EncodedStringWithOptions:0];
                    }
                }
                emit(o);
            });
        });
    });
}

/// Notifications arrive in bursts; coalesce them into one fetch.
static void scheduleFetch(void) {
    if (gPending) return;
    gPending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), gQueue, ^{
        gPending = NO;
        fetch();
    });
}

static void handle(NSString *line) {
    NSArray *parts = [line componentsSeparatedByString:@" "];
    NSString *cmd = parts.firstObject;
    double arg = parts.count > 1 ? [parts[1] doubleValue] : 0;
    if ([cmd isEqualToString:@"play"]) MRSendCommand(0, NULL);
    else if ([cmd isEqualToString:@"pause"]) MRSendCommand(1, NULL);
    else if ([cmd isEqualToString:@"toggle"]) MRSendCommand(2, NULL);
    else if ([cmd isEqualToString:@"next"]) MRSendCommand(4, NULL);
    else if ([cmd isEqualToString:@"prev"]) MRSendCommand(5, NULL);
    else if ([cmd isEqualToString:@"seek"] && MRSetElapsed) MRSetElapsed(arg);
    else if ([cmd isEqualToString:@"shuffle"] && MRSetShuffle) MRSetShuffle((int)arg);
    else if ([cmd isEqualToString:@"repeat"] && MRSetRepeat) MRSetRepeat((int)arg);
    else if ([cmd isEqualToString:@"refresh"]) gLastLine = nil;
    scheduleFetch();
}

static BOOL load(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    if (!h) return NO;
    MRGetInfo = dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    MRGetPlaying = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    MRGetClient = dlsym(h, "MRMediaRemoteGetNowPlayingClient");
    MRClientBundleID = dlsym(h, "MRNowPlayingClientGetBundleIdentifier");
    MRClientParentBundleID = dlsym(h, "MRNowPlayingClientGetParentAppBundleIdentifier");
    MRRegister = dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
    MRSendCommand = dlsym(h, "MRMediaRemoteSendCommand");
    MRSetElapsed = dlsym(h, "MRMediaRemoteSetElapsedTime");
    MRSetShuffle = dlsym(h, "MRMediaRemoteSetShuffleMode");
    MRSetRepeat = dlsym(h, "MRMediaRemoteSetRepeatMode");
    return MRGetInfo && MRGetPlaying && MRGetClient && MRRegister && MRSendCommand;
}

/// Entry point, installed by perl as an XSUB (its arguments are ignored).
/// Never returns: runs the main run loop until stdin closes.
__attribute__((visibility("default")))
void dl_stream(void *unusedInterpreter, void *unusedCV) {
    @autoreleasepool {
        if (!load()) {
            fprintf(stdout, "{\"type\":\"error\",\"message\":\"MediaRemote unavailable\"}\n");
            fflush(stdout);
            exit(2);
        }
        gQueue = dispatch_queue_create("app.dynamiclake.mediaremote", DISPATCH_QUEUE_SERIAL);
        MRRegister(gQueue);

        NSArray *names = @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingPlaybackQueueChangedNotification"];
        for (NSString *name in names) {
            [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil
                                                          usingBlock:^(NSNotification *n) { scheduleFetch(); }];
        }

        fprintf(stdout, "{\"type\":\"ready\"}\n");
        fflush(stdout);
        dispatch_async(gQueue, ^{ fetch(); });

        // Commands from the app. EOF means the app quit: exit with it.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            char buf[256];
            while (fgets(buf, sizeof buf, stdin)) {
                NSString *line = [[NSString stringWithUTF8String:buf]
                    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (line.length) dispatch_async(gQueue, ^{ handle(line); });
            }
            exit(0);
        });
    }
    CFRunLoopRun();
}
