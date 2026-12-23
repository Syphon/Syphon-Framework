//
//  SyphonServerBase.m
//  Syphon
//
//  Created by Tom Butterworth on 26/04/2019.
//

#import "SyphonServerBase.h"
#import "SyphonServerConnectionManager.h"
#import "SyphonPrivate.h"
#import <os/lock.h>

@interface SyphonServerBase (Private)
+ (void)retireRemainingServers;
@property (readonly) SyphonServerConnectionManager *connectionManager;
@end

__attribute__((destructor))
static void finalizer(void)
{
    [SyphonServerBase retireRemainingServers];
}

@implementation SyphonServerBase
{
    // Once our minimum version reaches 10.12, replace
    // this with os_unfair_lock
    os_unfair_lock _mdLock;

    NSString *_name;
    NSString *_uuid;
    NSString *_applicationGroup;
    BOOL _broadcasts;

    SyphonServerConnectionManager *_connectionManager;
    id<NSObject> _activityToken;

    IOSurfaceRef _surface;
    BOOL _pushPending;
}

+ (NSSet *)keyPathsForValuesAffectingValueForKey:(NSString *)key
{
    if ([key isEqualToString:@"serverDescription"])
    {
        return [NSSet setWithObject:@"name"];
    }
    else
    {
        return [super keyPathsForValuesAffectingValueForKey:key];
    }
}

+ (BOOL)automaticallyNotifiesObserversForKey:(NSString *)theKey
{
    BOOL automatic;
    if ([theKey isEqualToString:@"hasClients"])
    {
        automatic=NO;
    }
    else
    {
        automatic=[super automaticallyNotifiesObserversForKey:theKey];
    }
    return automatic;
}

- (id)init
{
    return [self initWithName:@"" options:nil];
}

- (instancetype)initWithName:(NSString *)serverName options:(NSDictionary<NSString *, id> *)options
{
    self = [super init];
    if (self)
    {
        if (serverName == nil)
        {
            serverName = @"";
        }
        _name = [serverName copy];
        // In the App Sandbox, Mach names can only be registered and looked up inside an application group
        _applicationGroup = SyphonLocalApplicationGroup();
        _uuid = SyphonCreateUUIDStringInApplicationGroup(_applicationGroup);

        NSNumber *isPrivate = [options objectForKey:SyphonServerOptionIsPrivate];
        if ([isPrivate respondsToSelector:@selector(boolValue)]
            && [isPrivate boolValue] == YES)
        {
            _broadcasts = NO;
        }
        else
        {
            _broadcasts = YES;
        }

        _mdLock = OS_UNFAIR_LOCK_INIT;

        _connectionManager = [[SyphonServerConnectionManager alloc] initWithUUID:_uuid options:options];

        [_connectionManager addObserver:self forKeyPath:@"hasClients" options:NSKeyValueObservingOptionPrior context:nil];

        if (![_connectionManager start])
        {
            return nil;
        }

        if (_broadcasts)
        {
            [[self class] addServerToRetireList:_uuid];
            [self startBroadcasts];
        }

        // Prevent this app from being suspended or terminated eg if it goes off-screen (MacOS 10.9+ only)
        NSProcessInfo *processInfo = [NSProcessInfo processInfo];
        if ([processInfo respondsToSelector:@selector(beginActivityWithOptions:reason:)])
        {
            NSActivityOptions options = NSActivityAutomaticTerminationDisabled | NSActivityBackground;
            _activityToken = [processInfo beginActivityWithOptions:options reason:_uuid];
        }
    }
    return self;
}

- (void)dealloc
{
    SYPHONLOG(@"Server deallocing, name: %@, UUID: %@", self.name, [self.serverDescription objectForKey:SyphonServerDescriptionUUIDKey]);
    // Don't call anything in the subclass, it has already been dealloc'd
    [self destroyBaseResources];
}

- (NSString*)name
{
    os_unfair_lock_lock(&_mdLock);
    NSString *result = _name;
    os_unfair_lock_unlock(&_mdLock);
    return result;
}

- (void)setName:(NSString *)newName
{
    if (newName == nil)
    {
        newName = @"";
    }
    newName = [newName copy];
    os_unfair_lock_lock(&_mdLock);
    _name = newName;
    SyphonServerConnectionManager *connectionManager = _connectionManager;
    os_unfair_lock_unlock(&_mdLock);
    [connectionManager setName:newName];
    if (_broadcasts)
    {
        [self broadcastServerUpdate];
    }
}

- (NSDictionary<NSString *, id<NSCoding>> *)serverDescription
{
    NSDictionary<NSString *, id<NSCoding>> *surface = self.connectionManager.surfaceDescription;
    if (!surface) surface = [NSDictionary dictionary];
    /*
     Getting the app name: helper tasks, command-line tools, etc, don't have a NSRunningApplication instance,
     so fall back to NSProcessInfo in those cases, then use an empty string as a last resort.

     http://developer.apple.com/library/mac/qa/qa1544/_index.html

     */
    NSString *appName = [[NSRunningApplication currentApplication] localizedName];
    if (!appName) appName = [[NSProcessInfo processInfo] processName];
    if (!appName) appName = [NSString string];

    NSMutableDictionary<NSString *, id<NSCoding>> *description = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithUnsignedInt:kSyphonDictionaryVersion], SyphonServerDescriptionDictionaryVersionKey,
            self.name, SyphonServerDescriptionNameKey,
            _uuid, SyphonServerDescriptionUUIDKey,
            appName, SyphonServerDescriptionAppNameKey,
            [NSArray arrayWithObject:surface], SyphonServerDescriptionSurfacesKey,
            nil];
    if (_applicationGroup)
    {
        [description setObject:_applicationGroup forKey:SyphonServerDescriptionApplicationGroupKey];
    }
    return [description copy];
}

- (BOOL)hasClients
{
    return self.connectionManager.hasClients;
}

/*
 The connection manager and surface are used from Metal command buffer completion handlers,
 which may run on any thread while -stop runs elsewhere, so they are only read under _mdLock.
 The caller retains the manager returned here, so a concurrent -stop cannot release it while it
 is in use.
 */
- (SyphonServerConnectionManager *)connectionManager
{
    os_unfair_lock_lock(&_mdLock);
    SyphonServerConnectionManager *result = _connectionManager;
    os_unfair_lock_unlock(&_mdLock);
    return result;
}

- (void)stop
{
    [self destroyBaseResources];
}

- (void)destroyBaseResources
{
    os_unfair_lock_lock(&_mdLock);
    SyphonServerConnectionManager *connectionManager = _connectionManager;
    _connectionManager = nil;
    IOSurfaceRef surface = _surface;
    _surface = NULL;
    os_unfair_lock_unlock(&_mdLock);
    if (connectionManager)
    {
        [connectionManager removeObserver:self forKeyPath:@"hasClients"];
        [connectionManager stop];
    }
    if (_broadcasts)
    {
        [self stopBroadcasts];
        [[self class] removeServerFromRetireList:_uuid];
    }
    if (_activityToken)
    {
        [[NSProcessInfo processInfo] endActivity:_activityToken];
        _activityToken = nil;
    }
    if (surface != NULL)
    {
        CFRelease(surface);
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    if ([keyPath isEqualToString:@"hasClients"])
    {
        if ([[change objectForKey:NSKeyValueChangeNotificationIsPriorKey] boolValue] == YES)
        {
            [self willChangeValueForKey:keyPath];
        }
        else
        {
            [self didChangeValueForKey:keyPath];
        }
    }
    else
    {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    }
}

- (void)destroySurface
{
    os_unfair_lock_lock(&_mdLock);
    IOSurfaceRef surface = _surface;
    _surface = NULL;
    os_unfair_lock_unlock(&_mdLock);
    if (surface)
    {
        CFRelease(surface);
    }
}

- (IOSurfaceRef)newSurfaceForWidth:(size_t)width height:(size_t)height options:(NSDictionary<NSString *, id> *)options
{
    os_unfair_lock_lock(&_mdLock);
    if (!_surface || IOSurfaceGetWidth(_surface) != width || IOSurfaceGetHeight(_surface) != height)
    {
        if (_surface)
        {
            CFRelease(_surface);
        }
        // init our texture and IOSurface
        NSDictionary<NSString *, id> *surfaceAttributes = @{(NSString*)kIOSurfaceIsGlobal: @(YES),
                                                            (NSString*)kIOSurfaceWidth: @(width),
                                                            (NSString*)kIOSurfaceHeight: @(height),
                                                            (NSString*)kIOSurfacePixelFormat: @(kCVPixelFormatType_32BGRA),
                                                            (NSString*)kIOSurfaceBytesPerElement: @(4U)};

        _surface =  IOSurfaceCreate((CFDictionaryRef) surfaceAttributes);

        _pushPending = YES;
    }
    if (_surface)
    {
        // Return retained (caller releases)
        CFRetain(_surface);
    }
    IOSurfaceRef result = _surface;
    os_unfair_lock_unlock(&_mdLock);
    return result;
}

- (void)publish
{
    IOSurfaceID surfaceID = 0;
    os_unfair_lock_lock(&_mdLock);
    SyphonServerConnectionManager *connectionManager = _connectionManager;
    BOOL pushPending = _pushPending && _surface != NULL;
    if (pushPending)
    {
        surfaceID = IOSurfaceGetID(_surface);
        _pushPending = NO;
    }
    os_unfair_lock_unlock(&_mdLock);
    if (pushPending)
    {
        // Push the new surface ID to clients
        [connectionManager setSurfaceID:surfaceID];
    }
    [connectionManager publishNewFrame];
}
#pragma mark Notification Handling for Server Presence
/*
 Broadcast and discovery is done via NSDistributedNotificationCenter. Servers notify announce, change (currently only affects name) and retirement.
 Discovery is done by a discovery-request notification, to which servers respond with an announce.
 Sandboxed servers whose ports are in an application group post encoded versions instead, see SyphonPrivate.h.

 If this gets unweildy we could move it into a SyphonBroadcaster class

 */

/*
 We track all instances and send a retirement broadcast for any which haven't been stopped when the code is unloaded.
 */

static os_unfair_lock mRetireListLock = OS_UNFAIR_LOCK_INIT;
static NSMutableSet *mRetireList = nil;

+ (void)addServerToRetireList:(NSString *)serverUUID
{
    os_unfair_lock_lock(&mRetireListLock);
    if (mRetireList == nil)
    {
        mRetireList = [[NSMutableSet alloc] initWithCapacity:1U];
    }
    [mRetireList addObject:serverUUID];
    os_unfair_lock_unlock(&mRetireListLock);
}

+ (void)removeServerFromRetireList:(NSString *)serverUUID
{
    os_unfair_lock_lock(&mRetireListLock);
    [mRetireList removeObject:serverUUID];
    if ([mRetireList count] == 0)
    {
        mRetireList = nil;
    }
    os_unfair_lock_unlock(&mRetireListLock);
}

+ (void)retireRemainingServers
{
    // take the set out of the global so we don't hold the spin-lock while we send the notifications
    // even though there should never be contention for this
    NSMutableSet *mySet = nil;
    os_unfair_lock_lock(&mRetireListLock);
    mySet = mRetireList;
    mRetireList = nil;
    os_unfair_lock_unlock(&mRetireListLock);
    for (NSString *uuid in mySet) {
        SYPHONLOG(@"Retiring a server at code unload time because it was not properly stopped");
        NSMutableDictionary *fakeServerDescription = [NSMutableDictionary dictionaryWithObject:uuid forKey:SyphonServerDescriptionUUIDKey];
        NSString *group = SyphonLocalApplicationGroup();
        if (group)
        {
            [fakeServerDescription setObject:group forKey:SyphonServerDescriptionApplicationGroupKey];
        }
        SyphonPostServerDescriptionNotification(SyphonServerRetire, SyphonServerDescriptionUUIDKey,
                                                SyphonServerRetireEncoded, fakeServerDescription);
    }
}

- (void)startBroadcasts
{
    // Register for any Announcement Requests.
    [[NSDistributedNotificationCenter defaultCenter] addObserver:self selector:@selector(handleDiscoveryRequest:) name:SyphonServerAnnounceRequest object:nil];

    [self broadcastServerAnnounce];
}

- (void) handleDiscoveryRequest:(NSNotification*) aNotification
{
    SYPHONLOG(@"Got Discovery Request");

    [self broadcastServerAnnounce];
}

- (void)broadcastServerAnnounce
{
    if (_broadcasts)
    {
        NSDictionary *description = self.serverDescription;
        SyphonPostServerDescriptionNotification(SyphonServerAnnounce, [description objectForKey:SyphonServerDescriptionUUIDKey],
                                                SyphonServerAnnounceEncoded, description);
    }
}

- (void)broadcastServerUpdate
{
    NSDictionary *description = self.serverDescription;
    SyphonPostServerDescriptionNotification(SyphonServerUpdate, [description objectForKey:SyphonServerDescriptionUUIDKey],
                                            SyphonServerUpdateEncoded, description);
}

- (void)stopBroadcasts
{
    [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
    NSDictionary *description = self.serverDescription;
    SyphonPostServerDescriptionNotification(SyphonServerRetire, [description objectForKey:SyphonServerDescriptionUUIDKey],
                                            SyphonServerRetireEncoded, description);
}

@end
