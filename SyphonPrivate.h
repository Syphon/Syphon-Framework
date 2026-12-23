/*
    SyphonPrivate.h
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

#define kSyphonDictionaryVersion 0U

#ifdef __OBJC__

#import <stdatomic.h> // For SyphonSafeBool

#define kSyphonIdentifier @"info.v002.Syphon"

// NSNotification names for Syphon's distributed notifications
#define SyphonServerAnnounceRequest @"info.v002.Syphon.ServerAnnounceRequest"
#define SyphonServerAnnounce @"info.v002.Syphon.ServerAnnounce"
#define SyphonServerRetire @"info.v002.Syphon.ServerRetire"
#define SyphonServerUpdate @"info.v002.Syphon.ServerUpdate"

/*
 The App Sandbox drops any distributed notification posted with a userInfo dictionary.
 Sandboxed servers whose ports are in an application group therefore announce, update and retire
 themselves with these notifications instead, which carry the server description as JSON in the
 notification object and have no userInfo. SyphonServerDirectory listens to both sets.
 Unsandboxed servers post only the notifications above, exactly as before.
 */
#define SyphonServerAnnounceEncoded @"info.v002.Syphon.ServerAnnounce.Encoded"
#define SyphonServerRetireEncoded @"info.v002.Syphon.ServerRetire.Encoded"
#define SyphonServerUpdateEncoded @"info.v002.Syphon.ServerUpdate.Encoded"

/*
 A sandboxed server can't look up the port of a client built with an older framework, whose name is outside
 the server's application group. It posts this notification, with a JSON object holding the client's name
 (SyphonClientUUIDKey) and its group (SyphonServerDescriptionApplicationGroupKey), and no userInfo.
 A relay running outside the sandbox (see Sandbox/SyphonLegacyRelay.js) registers an alias
 "<group>.<client name>" for the client's port, which the server may look up.
 */
#define SyphonClientAliasRequest @"info.v002.Syphon.ClientAliasRequest"
#define SyphonClientUUIDKey @"SyphonClientUUIDKey"


// Server-description keys // and content
extern NSString * const SyphonServerDescriptionUUIDKey; // NSString
extern NSString * const SyphonServerDescriptionNameKey; // NSString
extern NSString * const SyphonServerDescriptionAppNameKey; // NSString
// extern NSString * const SyphonServerDescriptionIconKey; // TODO: remove this from here if we continue to reconstruct the icon on the far side rather than pack it
extern NSString * const SyphonServerDescriptionDictionaryVersionKey; // NSNumber as unsigned int
extern NSString * const SyphonServerDescriptionSurfacesKey; // An NSArray of NSDictionaries describing each supported surface type
extern NSString * const SyphonServerDescriptionApplicationGroupKey; // NSString, only present when the server's Mach names are inside an application group
                                                                    // (App Sandbox). A client names its own port inside this group so the server may look it up.

// Surface-description (dictionary for SyphonServerDescriptionSurfacesKey) keys // and content
extern NSString * const SyphonSurfaceType;
extern NSString * const SyphonSurfaceTypeIOSurface;

// SyphonServer options
extern NSString * const SyphonServerOptionIsPrivate;
extern NSString * const SyphonServerOptionAntialiasSampleCount;
extern NSString * const SyphonServerOptionDepthBufferResolution;
extern NSString * const SyphonServerOptionStencilBufferResolution;

NSString *SyphonCreateUUIDString(void) NS_RETURNS_RETAINED;

// As SyphonCreateUUIDString(), inside the Mach name space of an application group ("<group>.info.v002.Syphon.<UUID>").
// With a nil group, the same as SyphonCreateUUIDString().
NSString *SyphonCreateUUIDStringInApplicationGroup(NSString *group) NS_RETURNS_RETAINED;

// The application group this process must name its Mach ports in, or nil to use the legacy names.
// Non-nil only in the App Sandbox, when the app has an application group and lacks the temporary
// exceptions that let it serve every Syphon client with the legacy names.
NSString *SyphonLocalApplicationGroup(void);

// Post a server-description notification: the legacy one (with userInfo) when this process can serve
// legacy clients, otherwise the encoded one if it names its ports in an application group.
void SyphonPostServerDescriptionNotification(NSString *legacyName, id legacyObject, NSString *encodedName, NSDictionary *description);

// The name under which a relay aliases a client's port for this process, or nil if this process can look the client up directly.
NSString *SyphonClientAliasName(NSString *clientUUID);

// Ask a relay to alias a client's port, see SyphonClientAliasRequest.
void SyphonPostClientAliasRequest(NSString *clientUUID);

// The server description carried by a legacy or an encoded notification, or nil if it is missing or malformed.
NSDictionary *SyphonServerDescriptionFromNotification(NSNotification *notification);

typedef atomic_int_fast32_t SyphonSafeBool;

BOOL SyphonSafeBoolGet(SyphonSafeBool *b);
void SyphonSafeBoolSet(SyphonSafeBool *b, BOOL value);

#endif

#pragma mark Communication Constants
/*
 
 Various constants used as message types in communications.
 
 Groupings are for one sender/receiver pair
 
 */
enum {
    SyphonMessageTypeAddClientForInfo = 0, /* Accompanying data is a NSString with the client's UUID.
											Server will send server description changes, IOSurfaceID changes and server retirement notices. */
	SyphonMessageTypeAddClientForFrames = 1, /* Accompanying data is a NSString with the client's UUID.
											  Server will send new frame notices. */
    SyphonMessageTypeRemoveClientForInfo = 2, /* Accompanying data is a NSString with the client's UUID.
											   Server will stop sending server description changes, IOSurfaceID changes and server retirement notices. */
	SyphonMessageTypeRemoveClientForFrames = 3 /* Accompanying data is a NSString with the client's UUID.
												Server will stop sending new frame notices. */
};

enum {
	SyphonMessageTypeUpdateServerName = 0, /* Accompanying data is the server name as NSString. */
	SyphonMessageTypeNewFrame = 1, /* No accompanying data. */
	SyphonMessageTypeUpdateSurfaceID = 2, /* Accompanying data is an unsigned integer value in a NSNumber representing a new IOSurfaceID */
	SyphonMessageTypeRetireServer = 3 /* No accompanying data. */
};
