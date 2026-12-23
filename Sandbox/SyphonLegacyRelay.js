#!/usr/bin/osascript -l JavaScript
/*
    SyphonLegacyRelay.js
    Syphon

    Makes Syphon servers in sandboxed apps (for example from the Mac App Store) visible to Syphon
    clients built with an older Syphon.framework, which only know the original announcements.

    A sandboxed server names its ports inside its application group and announces itself with
    notifications that older clients don't read. Running outside the App Sandbox, this relay
     - re-posts those announcements, updates and retirements in their original form, and
     - when such a server asks for it, registers an alias "<group>.<client port name>" for an older
       client's port, which the sandboxed server may look up. Frames still go directly from the
       server to the client; nothing passes through the relay.

    Installing: the user copies this file into the Application Scripts folder of the sandboxed app,
    ~/Library/Application Scripts/<app bundle identifier>/, and makes it executable. A sandboxed app
    cannot write there itself; it may offer a button that reveals the folder in the Finder. The app
    then runs it with NSUserUnixTask, which runs it outside the sandbox, keeping a pipe on its
    standard input. It can also be run from a terminal.

    usage: SyphonLegacyRelay.js [--group <application group>]... [--stay]
      --group  only relay servers in this application group (repeatable); default: every group
      --stay   keep running when standard input closes; by default the relay exits then, so it
               stops when the app that started it quits

    Same licence as Syphon (BSD 2-clause), see License.txt.
 */

ObjC.import('Foundation');
ObjC.import('stdlib');

const IDENTIFIER = 'info.v002.Syphon';
const UUID_KEY = 'SyphonServerDescriptionUUIDKey';
const GROUP_KEY = 'SyphonServerDescriptionApplicationGroupKey';
const CLIENT_KEY = 'SyphonClientUUIDKey';
const RELAYED = {
    'info.v002.Syphon.ServerAnnounce.Encoded': 'info.v002.Syphon.ServerAnnounce',
    'info.v002.Syphon.ServerUpdate.Encoded': 'info.v002.Syphon.ServerUpdate',
    'info.v002.Syphon.ServerRetire.Encoded': 'info.v002.Syphon.ServerRetire',
};
const ALIAS_REQUEST = 'info.v002.Syphon.ClientAliasRequest';
const ANNOUNCE_REQUEST = 'info.v002.Syphon.ServerAnnounceRequest';
const MAX_NAME_LENGTH = 127;
// JavaScript null would reach Objective-C as NSNull
const nil = $();

function run(argv) {
    const groups = [];
    let stay = false;
    for (let i = 0; i < argv.length; i++) {
        if (argv[i] === '--group' && i + 1 < argv.length) {
            groups.push(argv[++i]);
        } else if (argv[i] === '--stay') {
            stay = true;
        }
    }
    const isRelayedGroup = (group) => typeof group === 'string' && group.length > 0
        && (groups.length === 0 || groups.includes(group));

    const center = $.NSDistributedNotificationCenter.defaultCenter;
    const bootstrap = $.NSMachBootstrapServer.sharedInstance;
    const aliasedPorts = []; // keeps the aliased send rights alive

    // The JSON dictionary in a notification's object, or null
    const decode = (note) => {
        const object = note.object;
        if (object.isNil() || !object.isKindOfClass($.NSString)) {
            return null;
        }
        const data = object.dataUsingEncoding($.NSUTF8StringEncoding);
        const decoded = $.NSJSONSerialization.JSONObjectWithDataOptionsError(data, 0, nil);
        if (decoded.isNil() || !decoded.isKindOfClass($.NSDictionary)) {
            return null;
        }
        return decoded;
    };
    const string = (value) => (value.isNil() || !value.isKindOfClass($.NSString)) ? null : ObjC.unwrap(value);

    ObjC.registerSubclass({
        name: 'SyphonLegacyRelay',
        methods: {
            'relay:': {
                types: ['void', ['id']],
                implementation: function (note) {
                    const description = decode(note);
                    if (description === null) {
                        return;
                    }
                    const uuid = string(description.objectForKey(UUID_KEY));
                    const group = string(description.objectForKey(GROUP_KEY));
                    // Only servers whose port is inside the group they name, as the framework requires
                    if (!isRelayedGroup(group) || uuid === null || !uuid.startsWith(group + '.' + IDENTIFIER + '.')) {
                        return;
                    }
                    const legacyName = RELAYED[ObjC.unwrap(note.name)];
                    center.postNotificationNameObjectUserInfoDeliverImmediately($(legacyName), $(uuid), description, true);
                },
            },
            'alias:': {
                types: ['void', ['id']],
                implementation: function (note) {
                    const request = decode(note);
                    if (request === null) {
                        return;
                    }
                    const client = string(request.objectForKey(CLIENT_KEY));
                    const group = string(request.objectForKey(GROUP_KEY));
                    if (!isRelayedGroup(group) || client === null || !client.startsWith(IDENTIFIER + '.')) {
                        return;
                    }
                    const alias = group + '.' + client;
                    if (alias.length > MAX_NAME_LENGTH) {
                        return;
                    }
                    const port = bootstrap.portForName($(client));
                    if (port.isNil()) {
                        return;
                    }
                    if (bootstrap.registerPortName(port, $(alias))) {
                        aliasedPorts.push(port);
                    }
                },
            },
            'input:': {
                types: ['void', ['id']],
                implementation: function (note) {
                    const data = note.userInfo.objectForKey($.NSFileHandleNotificationDataItem);
                    if (data.isNil() || Number(data.length) === 0) {
                        // The app that started us has quit
                        $.exit(0);
                    }
                    note.object.readInBackgroundAndNotify;
                },
            },
        },
    });

    const relay = $.SyphonLegacyRelay.alloc.init;
    for (const name of Object.keys(RELAYED)) {
        center.addObserverSelectorNameObject(relay, 'relay:', $(name), nil);
    }
    center.addObserverSelectorNameObject(relay, 'alias:', $(ALIAS_REQUEST), nil);
    if (!stay) {
        const input = $.NSFileHandle.fileHandleWithStandardInput;
        $.NSNotificationCenter.defaultCenter.addObserverSelectorNameObject(relay, 'input:', $.NSFileHandleReadCompletionNotification, input);
        input.readInBackgroundAndNotify;
    }
    // Servers already running announce themselves again, and so get relayed
    center.postNotificationNameObjectUserInfoDeliverImmediately($(ANNOUNCE_REQUEST), nil, nil, true);

    const runLoop = $.NSRunLoop.currentRunLoop;
    for (;;) {
        runLoop.runModeBeforeDate($.NSDefaultRunLoopMode, $.NSDate.distantFuture);
    }
}
