# Syphon in the App Sandbox: tests and findings

This folder holds small test tools and a script that check Syphon servers running inside the macOS
App Sandbox, as a Mac App Store app must. It also records what was tried and measured; see
[issue #10](https://github.com/Syphon/Syphon-Framework/issues/10) for the background.

## Running the tests

```sh
Tests/Sandbox/run-sandbox-tests.sh
```

The script builds this framework ("patched") and an upstream revision ("stock"; `STOCK_REF`, or
`STOCK_FRAMEWORK` to use a framework copied out of an app such as OBS). It then builds ad-hoc-signed
app bundles with the entitlement files in `Entitlements/` and runs each scenario: one client, one or
more servers, about 6 s each at 30 fps. A scenario passes when every server is discovered, delivers at
least 100 frames with at least 50 distinct pixel values, and is seen to retire when it quits. Servers
are named `SbTest…`; other Syphon clients running on the Mac will see them while the tests run.

| Tool | Role |
|---|---|
| `SyphonTestServer.m` | Metal server, 256x256, pixels encode the frame number |
| `SyphonTestClient.m` | Watches `SyphonServerDirectory`, connects a `SyphonMetalClient`, counts frames |
| `SyphonHostilePoster.m` | Posts malformed and spoofed encoded notifications while a scenario runs |
| `../../Sandbox/SyphonLegacyRelay.js` | The optional relay script; the test installs it for one app and removes it afterwards |

With `SYPHON_TEST_RELAY=<application group>` the test server starts the relay itself with
`NSUserUnixTask`, as a sandboxed app would, from
`~/Library/Application Scripts/info.v002.Syphon.Tests.SbGroupRelayPatched/`.

| Entitlements file | Contents | Mac App Store |
|---|---|---|
| `Sandbox` | `app-sandbox` | yes, but Syphon cannot register its port |
| `SandboxAppGroup` | `app-sandbox`, `application-groups` | yes: standard entitlements, no exception |
| `SandboxTemporaryExceptions` | `app-sandbox`, `temporary-exception.mach-register.global-name` = `info.v002.Syphon.*`, `temporary-exception.sbpl` = `(allow distributed-notification-post)` and `(allow mach-lookup (global-name-prefix "info.v002.Syphon."))` | no (see below) |
| `SandboxSBPLOnly` | `app-sandbox`, `temporary-exception.sbpl` only | no |
| `SandboxAppGroupTemporaryExceptions` | `SandboxAppGroup` plus the temporary exceptions above | no |
| `SandboxAppGroupNotificationRule` | `SandboxAppGroup` plus only `(allow distributed-notification-post)` | no |

The test application group is `ABCDE12345.info.v002.Syphon.Tests`; ad-hoc signing does not check that
the team owns it.

Result on macOS 27.2.1 (Apple M1 Max, Xcode 27.2), stock = upstream `f476167` and, separately, the
Syphon.framework bundled with OBS 32.2.2: all scenarios pass.

| Scenario | Result |
|---|---|
| sandbox + app group, patched server → patched client | found in 1.4 s, 179 frames, retired |
| sandbox + app group, patched server → stock client | not visible (expected) |
| sandbox + app group, server quits and relaunches | both instances found and retired |
| sandbox + app group, two servers at once | both found, 179–180 frames each |
| sandbox + app group, patched server → sandboxed client in the same group | found, 179 frames |
| sandbox + app group, server renames itself | update seen, new name listed |
| sandbox + app group, malformed and spoofed encoded notifications posted meanwhile | ignored; server still listed and retired once |
| sandbox + app group + relay script started by the server → stock client | found in 1.1–1.7 s, 175 frames, retired |
| sandbox + app group + relay script, rename, quit and relaunch → stock client | both instances found, renamed and retired |
| sandbox + app group + relay script → patched client | found in 1.1 s, 179 frames, retired once |
| sandbox + app group + both temporary exceptions, patched server → stock client | found, 179 frames (original announcements and port names) |
| sandbox + app group + notification rule only, patched server | stock client: not visible; patched client: found |
| sandbox + app group, stock server | init returns nil (needs the patch) |
| sandbox only, patched server | init returns nil (needs an app group) |
| sandbox + temporary exceptions, patched or stock server → stock client | found, 179 frames, retired |
| sandbox + SBPL only, patched server → stock client | found, 179 frames, retired |
| no sandbox, every patched/stock combination | unchanged |

### With OBS

OBS 33.0.3 as downloaded from obsproject.com (not the Mac App Store), unmodified, with a separate
configuration folder, driven through obs-websocket: a Syphon source was added, the test server chosen
from its list, and the source's pixels sampled for 3 s.

| Server | In OBS's list | Frames |
|---|---|---|
| no sandbox | yes | 256x256, 23 distinct pixel values |
| sandbox + temporary exceptions | yes | 256x256, 28 distinct values |
| sandbox + app group only | no (expected) | — |
| sandbox + app group, relay script started by the server | yes, in 0.5 s | 256x256, 28 distinct values |
| same, server quits and starts again (new UUID) | OBS reconnects by itself | 27 distinct values |

## Findings log

Measured on this Mac only; ad-hoc signing; no App Store submission was made.

1. **Posting APIs.** From a process with only `app-sandbox`, a distributed notification carrying
   `userInfo` is dropped with `*** attempt to post distributed notification '…' thwarted by sandboxing`,
   for all of: `-[NSDistributedNotificationCenter postNotificationName:object:userInfo:deliverImmediately:]`,
   the `options:` variant with `NSNotificationDeliverImmediately | NSNotificationPostToAllSessions`,
   `CFNotificationCenterPostNotificationWithOptions` with `kCFNotificationDeliverImmediately` with and
   without `kCFNotificationPostToAllSessions`, and `CFNotificationCenterPostNotification`. The check runs
   in the posting process before anything is sent, so the observer's suspension behaviour plays no part.
   With `userInfo` nil and a string `object`, every variant is delivered. A sandboxed observer receives
   notifications with `userInfo` from an unsandboxed poster: only posting is restricted.
2. **The sandbox rule.** The operation is `distributed-notification-post`. The app sandbox profile
   (`/System/Library/Sandbox/Profiles/application.sb`) never allows it, and no documented entitlement
   does. The undocumented `com.apple.security.temporary-exception.sbpl` with
   `(allow distributed-notification-post)` lets every variant above deliver `userInfo`. Adding a
   notification-name, name-prefix or name-regex filter to that rule makes it ineffective again.
   Apple does not list this key among its temporary exceptions, and App Review has rejected it
   ([forum thread](https://developer.apple.com/forums/thread/111046)).
3. **Mach names.** In `application.sb`, `temporary-exception.mach-register.global-name` accepts a
   trailing `*` as a prefix, but `temporary-exception.mach-lookup.global-name` is matched literally. A
   sandboxed server can therefore register `info.v002.Syphon.<UUID>` but cannot look up a client's
   `info.v002.Syphon.<UUID>` port: with the stock framework and the documented exceptions, a stock
   client discovers the server, but the server never gets a client (`hasClients` stays 0, no frames).
   Only an SBPL `mach-lookup` prefix rule fixes that. The `application-groups` entitlement, by contrast,
   allows `mach-register` and `mach-lookup` for every name starting with `<group>.`, with no exception;
   this is the documented rule for `CFMessagePort` names in sandboxed apps.
4. **Frames.** A global IOSurface created by a sandboxed server is found by `IOSurfaceLookup` in an
   unsandboxed or sandboxed client: every frame arrives with its own pixel value. No entitlement is
   involved. (`kIOSurfaceIsGlobal` is deprecated since macOS 10.11, see issue #47; this change does not
   depend on it any more than Syphon already does.)
5. **Discovery channels compared.** (a) The description as a string in the notification `object`
   needs no entitlement and reaches every observer: chosen. (b) A registry file in an app-group
   container only helps apps in the same group and needs polling or file events. (c) A fixed Mach or XPC
   service name outside the app's group needs a `mach-register` temporary exception. (d) Bonjour on
   loopback needs the network client and server entitlements and triggers the Local Network prompt;
   Darwin `notify(3)` carries no payload. None of (b)–(d) helps existing clients either.
6. **A relay outside the sandbox.** A script in `~/Library/Application Scripts/<bundle id>/`, started by
   the sandboxed app with `NSUserUnixTask`, runs outside the App Sandbox. From there it can re-post the
   encoded announcements with `userInfo`, and look up a client's `info.v002.Syphon.<UUID>` port and
   register it again under `<group>.info.v002.Syphon.<UUID>`, which the sandboxed server may look up.
   Older clients then discover the server and receive its frames; nothing but the two notifications
   and the Mach port name goes through the relay. The app cannot install the script itself: it cannot
   write that folder, and App Review has rejected apps that copy helper scripts there (guideline 2.4.5).
   Apple's documented use is scripts that the user adds; an app may reveal the folder in the Finder.
   The relay is written in JavaScript for Automation because `osascript` ships with macOS, so the user
   installs one text file and nothing else.

## What existing clients need

A client sees sandboxed servers once it is built with a Syphon.framework that includes this change; no
code change is needed when it uses `SyphonServerDirectory` and the `SyphonClient` classes (OBS's
`mac-syphon` plugin, for example, subclasses `SyphonClientBase`). Until then, an unmodified client sees
a sandboxed server only if the user installs the relay script for that app (or runs it themselves, or
from any unsandboxed helper), or if the server uses the temporary exceptions above, which the Mac App
Store does not accept.

## Limits

- The port names must stay under 128 bytes, so the application group can be at most 73 characters;
  the framework logs a warning otherwise.
- The framework uses the app's first application group. A helper process that inherits the app's
  sandbox (`com.apple.security.inherit`) is not supported.
- A sandboxed server reaches an older, unsandboxed client only through the relay's alias. Without the
  relay it retries for about 2 s, then gives up on that client.
- This change is about sandboxed servers. A sandboxed client still cannot look up the port of a server
  outside its own application group; it can connect to servers in its group (tested above).
