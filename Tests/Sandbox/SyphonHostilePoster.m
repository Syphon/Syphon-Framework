/*
    SyphonHostilePoster.m
    Syphon sandbox tests

    Posts malformed and spoofed encoded server notifications, as any (sandboxed) process could.
    A patched client must not crash, and must not retire or rename the target server, whose port
    is not in an application group.

    Only the encoded notifications are posted: clients built with an older framework don't listen to
    them, so this cannot disturb them. (Older clients do crash on a legacy announce without userInfo.)

    usage: SyphonHostilePoster <target server UUID>
 */

#import <Foundation/Foundation.h>

static NSString *JSON(id object)
{
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

int main(int argc, const char * argv[])
{
    @autoreleasepool {
        NSString *target = argc > 1 ? @(argv[1]) : @"info.v002.Syphon.00000000-0000-0000-0000-000000000000";
        NSString *uuidKey = @"SyphonServerDescriptionUUIDKey";
        NSString *groupKey = @"SyphonServerDescriptionApplicationGroupKey";
        NSArray *surfaces = @[@{@"SyphonSurfaceType": @"SyphonSurfaceTypeIOSurface"}];
        NSArray<NSArray *> *posts = @[
            @[@"Announce", @"not json"],
            @[@"Announce", @"[1,2,3]"],
            @[@"Announce", JSON(@{uuidKey: @1})],
            @[@"Announce", JSON(@{uuidKey: @"G.info.v002.Syphon.A", groupKey: @"G", @"SyphonServerDescriptionAppNameKey": @1})],
            @[@"Announce", JSON(@{uuidKey: @"G.info.v002.Syphon.B", groupKey: @"G", @"SyphonServerDescriptionNameKey": [NSNull null]})],
            @[@"Announce", JSON(@{uuidKey: @"G.info.v002.Syphon.C", groupKey: @"G", @"SyphonServerDescriptionSurfacesKey": @"x"})],
            @[@"Announce", JSON(@{uuidKey: @"G.info.v002.Syphon.D", groupKey: @"G", @"SyphonServerDescriptionSurfacesKey": @[@1]})],
            @[@"Announce", JSON(@{uuidKey: @"G.info.v002.Syphon.E", groupKey: @"G", @"SyphonServerDescriptionDictionaryVersionKey": @"0"})],
            @[@"Announce", JSON(@{uuidKey: @"G.info.v002.Syphon.F", groupKey: @"G", @"SyphonServerDescriptionIconKey": @"icon"})],
            // Spoofs aimed at an unsandboxed server
            @[@"Update", JSON(@{uuidKey: target, @"SyphonServerDescriptionNameKey": @"spoofed", @"SyphonServerDescriptionSurfacesKey": surfaces})],
            @[@"Update", JSON(@{uuidKey: target, groupKey: @"G", @"SyphonServerDescriptionNameKey": @"spoofed", @"SyphonServerDescriptionSurfacesKey": surfaces})],
            @[@"Retire", JSON(@{uuidKey: target})],
            @[@"Retire", JSON(@{uuidKey: target, groupKey: @""})],
            @[@"Retire", JSON(@{uuidKey: target, groupKey: @"info"})],
        ];
        NSDistributedNotificationCenter *center = [NSDistributedNotificationCenter defaultCenter];
        for (NSArray *post in posts)
        {
            NSString *name = [NSString stringWithFormat:@"info.v002.Syphon.Server%@.Encoded", post[0]];
            [center postNotificationName:name object:post[1] userInfo:nil deliverImmediately:YES];
        }
        // A non-string object
        [center postNotificationName:@"info.v002.Syphon.ServerAnnounce.Encoded" object:nil userInfo:nil deliverImmediately:YES];
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
        printf("HOSTILE posted %lu notifications at %s\n", (unsigned long)posts.count + 1, target.UTF8String);
    }
    return 0;
}
