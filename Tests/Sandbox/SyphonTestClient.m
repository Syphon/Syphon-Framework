/*
    SyphonTestClient.m
    Syphon sandbox tests

    Watches SyphonServerDirectory for servers whose name starts with a prefix, connects a
    SyphonMetalClient to each, and counts frames and distinct pixel values.

    usage: SyphonTestClient <name-prefix> <seconds>
    Prints one line per server seen:
    RESULT <name> uuid=<uuid> found=1 frames=<n> distinct=<n> retired=<0|1> discover_s=<seconds> renamed=<new name or ->
    or "RESULT none" if no server matched.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <Syphon/Syphon.h>
#import <stdatomic.h>

@interface TestConnection : NSObject
@property (copy) NSString *name;
@property (copy) NSString *uuid;
@property (copy) NSString *renamedTo;
@property (strong) SyphonMetalClient *client;
@property (strong) NSMutableSet<NSNumber *> *values;
@property double discoverTime;
@property BOOL retired;
@end

@implementation TestConnection
{
@public
    atomic_uint frames;
}
@end

int main(int argc, const char * argv[])
{
    @autoreleasepool {
        NSString *prefix = argc > 1 ? @(argv[1]) : @"";
        double seconds = argc > 2 ? atof(argv[2]) : 10.0;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSMutableDictionary<NSString *, TestConnection *> *connections = [NSMutableDictionary dictionary];
        double start = CFAbsoluteTimeGetCurrent();

        [[NSNotificationCenter defaultCenter] addObserverForName:SyphonServerRetireNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            TestConnection *connection = connections[note.userInfo[SyphonServerDescriptionUUIDKey]];
            if (connection)
            {
                connection.retired = YES;
                [connection.client stop];
                connection.client = nil;
                printf("CLIENT retired %s t=%.2f\n", connection.name.UTF8String, CFAbsoluteTimeGetCurrent() - start);
                fflush(stdout);
            }
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:SyphonServerUpdateNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            TestConnection *connection = connections[note.userInfo[SyphonServerDescriptionUUIDKey]];
            NSString *name = note.userInfo[SyphonServerDescriptionNameKey];
            if (connection && ![name isEqualToString:connection.name])
            {
                connection.renamedTo = name;
                printf("CLIENT renamed %s to %s t=%.2f\n", connection.name.UTF8String, name.UTF8String, CFAbsoluteTimeGetCurrent() - start);
                fflush(stdout);
            }
        }];

        NSTimer *poll = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) {
            for (NSDictionary *description in [[SyphonServerDirectory sharedDirectory] servers])
            {
                NSString *name = description[SyphonServerDescriptionNameKey];
                NSString *uuid = description[SyphonServerDescriptionUUIDKey];
                if (![name hasPrefix:prefix] || connections[uuid] != nil)
                {
                    continue;
                }
                TestConnection *connection = [TestConnection new];
                connection.name = name;
                connection.uuid = uuid;
                connection.values = [NSMutableSet set];
                connection.discoverTime = CFAbsoluteTimeGetCurrent() - start;
                printf("CLIENT found %s uuid=%s t=%.2f\n", name.UTF8String, uuid.UTF8String, connection.discoverTime);
                fflush(stdout);
                __weak TestConnection *weakConnection = connection;
                connection.client = [[SyphonMetalClient alloc] initWithServerDescription:description device:device options:nil newFrameHandler:^(SyphonMetalClient *client) {
                    TestConnection *strongConnection = weakConnection;
                    id<MTLTexture> image = [client newFrameImage];
                    if (strongConnection == nil || image == nil)
                    {
                        return;
                    }
                    uint8_t pixel[4] = {0};
                    [image getBytes:pixel bytesPerRow:image.width * 4 fromRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0];
                    atomic_fetch_add(&strongConnection->frames, 1);
                    @synchronized (strongConnection.values) {
                        [strongConnection.values addObject:@(pixel[0])];
                    }
                }];
                connections[uuid] = connection;
            }
        }];
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
        [poll invalidate];

        if (connections.count == 0)
        {
            printf("RESULT none\n");
        }
        for (TestConnection *connection in connections.allValues)
        {
            NSUInteger distinct;
            @synchronized (connection.values) {
                distinct = connection.values.count;
            }
            printf("RESULT %s uuid=%s found=1 frames=%u distinct=%lu retired=%d discover_s=%.2f renamed=%s\n",
                   connection.name.UTF8String, connection.uuid.UTF8String, atomic_load(&connection->frames),
                   (unsigned long)distinct, connection.retired, connection.discoverTime,
                   connection.renamedTo ? connection.renamedTo.UTF8String : "-");
            [connection.client stop];
        }
        fflush(stdout);
    }
    return 0;
}
