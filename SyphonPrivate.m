/*
    SyphonConstants.c
    Syphon

     Copyright 2010-2011 bangnoise (Tom Butterworth) & vade (Anton Marini).
     All rights reserved.
     
     Redistribution and use in source and binary forms, with or without
     modification, are permitted provided that the following conditions are met:
     
     * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
     
     * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
     
     THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
     ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
     WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
     DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDERS BE LIABLE FOR ANY
     DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
     (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
     LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
     ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
     (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
     SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#import "SyphonPrivate.h"
#import "SyphonServerDirectory.h"
#import <Security/Security.h>

NSString * const SyphonServerDescriptionDictionaryVersionKey = @"SyphonServerDescriptionDictionaryVersionKey";
NSString * const SyphonServerDescriptionUUIDKey = @"SyphonServerDescriptionUUIDKey";
NSString * const SyphonServerDescriptionNameKey = @"SyphonServerDescriptionNameKey";
NSString * const SyphonServerDescriptionAppNameKey = @"SyphonServerDescriptionAppNameKey";
NSString * const SyphonServerDescriptionIconKey = @"SyphonServerDescriptionIconKey";
NSString * const SyphonServerDescriptionSurfacesKey = @"SyphonServerDescriptionSurfacesKey";
NSString * const SyphonServerDescriptionApplicationGroupKey = @"SyphonServerDescriptionApplicationGroupKey";

NSString * const SyphonSurfaceType = @"SyphonSurfaceType";
NSString * const SyphonSurfaceTypeIOSurface = @"SyphonSurfaceTypeIOSurface";

NSString * const SyphonServerOptionIsPrivate = @"SyphonServerOptionIsPrivate";
NSString * const SyphonServerOptionAntialiasSampleCount = @"SyphonServerOptionAntialiasSampleCount";
NSString * const SyphonServerOptionDepthBufferResolution = @"SyphonServerOptionDepthBufferResolution";
NSString * const SyphonServerOptionStencilBufferResolution = @"SyphonServerOptionStencilBufferResolution";

NSString *SyphonCreateUUIDString(void)
{
	// generate UUID
	CFUUIDRef	uuidObj = CFUUIDCreate(nil);
	CFStringRef uuid = CFUUIDCreateString(nil, uuidObj);
	CFRelease(uuidObj);
	NSString *result = [[NSString alloc] initWithFormat:@"%@.%@", kSyphonIdentifier, uuid];
	CFRelease(uuid);
	return result;
}

#pragma mark App Sandbox

static id SyphonCopyEntitlementValue(NSString *key)
{
    SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
    if (task == NULL)
    {
        return nil;
    }
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, (__bridge CFStringRef)key, NULL);
    CFRelease(task);
    return CFBridgingRelease(value);
}

// The strings of an entitlement whose value is a string or an array of strings
static NSArray<NSString *> *SyphonCopyEntitlementStrings(NSString *key)
{
    id value = SyphonCopyEntitlementValue(key);
    if ([value isKindOfClass:[NSString class]])
    {
        value = @[value];
    }
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    if ([value isKindOfClass:[NSArray class]])
    {
        for (id item in value)
        {
            if ([item isKindOfClass:[NSString class]] && [item length] > 0)
            {
                [result addObject:item];
            }
        }
    }
    return result;
}

// YES if one of the SBPL exception rules contains all the given fragments
static BOOL SyphonSBPLRulesContain(NSArray<NSString *> *rules, NSArray<NSString *> *fragments)
{
    for (NSString *rule in rules)
    {
        BOOL all = YES;
        for (NSString *fragment in fragments)
        {
            if (![rule containsString:fragment])
            {
                all = NO;
            }
        }
        if (all)
        {
            return YES;
        }
    }
    return NO;
}

static BOOL mServesLegacyClients = YES;
static NSString *mLocalApplicationGroup = nil;

/*
 Outside the App Sandbox, or in a sandboxed app given temporary exceptions that already let it work
 with every Syphon client, nothing changes. Otherwise a sandboxed app names its Mach ports inside its
 first application group and announces its servers with the encoded notifications.
 A helper that inherits its parent's sandbox (com.apple.security.inherit) shows no application group
 here, so it keeps the legacy names and cannot create a server.
 */
static void SyphonLoadSandboxState(void)
{
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        id sandbox = SyphonCopyEntitlementValue(@"com.apple.security.app-sandbox");
        if (![sandbox respondsToSelector:@selector(boolValue)] || ![sandbox boolValue])
        {
            return;
        }
        NSArray<NSString *> *rules = SyphonCopyEntitlementStrings(@"com.apple.security.temporary-exception.sbpl");
        // A mach-register exception ending in * matches a prefix; a mach-lookup exception is matched literally
        BOOL canRegisterLegacyNames = SyphonSBPLRulesContain(rules, @[@"mach-register", @"\"info.v002"]);
        for (NSString *name in SyphonCopyEntitlementStrings(@"com.apple.security.temporary-exception.mach-register.global-name"))
        {
            if ([name hasSuffix:@"*"] && [kSyphonIdentifier @"." hasPrefix:[name substringToIndex:[name length] - 1]])
            {
                canRegisterLegacyNames = YES;
            }
        }
        BOOL canLookUpLegacyNames = SyphonSBPLRulesContain(rules, @[@"mach-lookup", @"\"info.v002"]);
        // The sandbox drops distributed notifications with a userInfo dictionary unless this undocumented exception is present
        BOOL canPostUserInfo = SyphonSBPLRulesContain(rules, @[@"(allow distributed-notification-post"]);

        mServesLegacyClients = canRegisterLegacyNames && canLookUpLegacyNames && canPostUserInfo;
        if (!mServesLegacyClients)
        {
            mLocalApplicationGroup = [SyphonCopyEntitlementStrings(@"com.apple.security.application-groups") firstObject];
        }
    });
}

NSString *SyphonLocalApplicationGroup(void)
{
    SyphonLoadSandboxState();
    return mLocalApplicationGroup;
}

NSString *SyphonCreateUUIDStringInApplicationGroup(NSString *group)
{
    NSString *uuid = SyphonCreateUUIDString();
    if ([group length] == 0)
    {
        return uuid;
    }
    NSString *result = [[NSString alloc] initWithFormat:@"%@.%@", group, uuid];
    // Longer names are truncated by CFMessagePort and may collide
    if ([result lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >= 128)
    {
        NSLog(@"Syphon: application group \"%@\" is too long for a Mach service name; use a group of at most 73 characters.", group);
    }
    return result;
}

#pragma mark Server Description Notifications

void SyphonPostServerDescriptionNotification(NSString *legacyName, id legacyObject, NSString *encodedName, NSDictionary *description)
{
    SyphonLoadSandboxState();
    NSDistributedNotificationCenter *center = [NSDistributedNotificationCenter defaultCenter];
    if (mServesLegacyClients)
    {
        [center postNotificationName:legacyName object:legacyObject userInfo:description deliverImmediately:YES];
    }
    else if (mLocalApplicationGroup)
    {
        NSData *data = nil;
        if ([NSJSONSerialization isValidJSONObject:description])
        {
            data = [NSJSONSerialization dataWithJSONObject:description options:0 error:NULL];
        }
        NSString *encoded = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        if (encoded)
        {
            [center postNotificationName:encodedName object:encoded userInfo:nil deliverImmediately:YES];
        }
    }
}

NSString *SyphonClientAliasName(NSString *clientUUID)
{
    NSString *group = SyphonLocalApplicationGroup();
    if (group == nil || [clientUUID hasPrefix:[group stringByAppendingString:@"."]])
    {
        return nil;
    }
    return [NSString stringWithFormat:@"%@.%@", group, clientUUID];
}

void SyphonPostClientAliasRequest(NSString *clientUUID)
{
    NSString *group = SyphonLocalApplicationGroup();
    if (group == nil || clientUUID == nil)
    {
        return;
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{SyphonClientUUIDKey: clientUUID, SyphonServerDescriptionApplicationGroupKey: group}
                                                   options:0
                                                     error:NULL];
    NSString *request = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:SyphonClientAliasRequest object:request userInfo:nil deliverImmediately:YES];
}

static BOOL SyphonIsOptionalString(id value)
{
    return value == nil || [value isKindOfClass:[NSString class]];
}

NSDictionary *SyphonServerDescriptionFromNotification(NSNotification *notification)
{
    // Any process may post these notifications: check the type of everything a client reads
    id description;
    NSString *name = [notification name];
    BOOL encoded = [name isEqualToString:SyphonServerAnnounceEncoded]
                    || [name isEqualToString:SyphonServerUpdateEncoded]
                    || [name isEqualToString:SyphonServerRetireEncoded];
    if (encoded)
    {
        id object = [notification object];
        NSData *data = [object isKindOfClass:[NSString class]] ? [(NSString *)object dataUsingEncoding:NSUTF8StringEncoding] : nil;
        description = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    }
    else
    {
        description = [notification userInfo];
    }
    if (![description isKindOfClass:[NSDictionary class]])
    {
        return nil;
    }
    NSString *uuid = [description objectForKey:SyphonServerDescriptionUUIDKey];
    NSString *group = [description objectForKey:SyphonServerDescriptionApplicationGroupKey];
    id version = [description objectForKey:SyphonServerDescriptionDictionaryVersionKey];
    id surfaces = [description objectForKey:SyphonServerDescriptionSurfacesKey];
    if (![uuid isKindOfClass:[NSString class]]
        || !SyphonIsOptionalString([description objectForKey:SyphonServerDescriptionNameKey])
        || !SyphonIsOptionalString([description objectForKey:SyphonServerDescriptionAppNameKey])
        || !SyphonIsOptionalString(group)
        || (version != nil && ![version isKindOfClass:[NSNumber class]])
        || (surfaces != nil && ![surfaces isKindOfClass:[NSArray class]]))
    {
        return nil;
    }
    for (id surface in surfaces)
    {
        if (![surface isKindOfClass:[NSDictionary class]] || !SyphonIsOptionalString([surface objectForKey:SyphonSurfaceType]))
        {
            return nil;
        }
    }
    // An encoded notification can only describe a server whose port is inside the application group it names
    if (encoded || group)
    {
        NSString *prefix = [NSString stringWithFormat:@"%@.%@.", group, kSyphonIdentifier];
        if ([group length] == 0 || ![uuid hasPrefix:prefix])
        {
            return nil;
        }
    }
    // The icon is never sent; clients add it from the running application
    if ([description objectForKey:SyphonServerDescriptionIconKey])
    {
        NSMutableDictionary *copy = [description mutableCopy];
        [copy removeObjectForKey:SyphonServerDescriptionIconKey];
        description = copy;
    }
    return description;
}

BOOL SyphonSafeBoolGet(SyphonSafeBool *b)
{
	return (*b == 0 ? NO : YES);
}

void SyphonSafeBoolSet(SyphonSafeBool *b, BOOL value)
{
	bool result;
	int32_t new = value ? 1 : 0;
	do {
		int32_t old = *b;
        result = atomic_compare_exchange_strong(b, &old, new);
	} while (!result);
}
