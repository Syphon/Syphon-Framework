Syphon is an open source Mac OS X technology that allows applications to share video and still images with one another in realtime. 

See http://syphon.github.io for more information.

This project hosts the Syphon.framework for developers who want to integrate Syphon in their own software. If you are looking for the Syphon plugins for Quartz Composer, Max/Jitter, FFGL, etc, the project for the Syphon Implementations currently at http://github.com/Syphon

## Servers in the App Sandbox (Mac App Store)

A Syphon server can run inside the App Sandbox with no temporary exception entitlement:

- Give the app the `com.apple.security.application-groups` entitlement with an app group it owns
  (for example `TEAMID.com.example.app`). The sandbox only lets an app register and look up Mach names
  inside its app groups, so a sandboxed server names its port `<first app group>.info.v002.Syphon.<UUID>`.
- The sandbox drops distributed notifications that carry a `userInfo` dictionary, so a sandboxed server
  also announces, updates and retires itself with `info.v002.Syphon.ServerAnnounce.Encoded`,
  `…ServerUpdate.Encoded` and `…ServerRetire.Encoded`. These carry the server description as JSON in
  the notification object.
- Clients need a Syphon.framework that includes this change; rebuilding is enough, no code change.
  `SyphonServerDirectory` then lists sandboxed servers, and a client names its own port inside the
  server's app group so the server can reach it.
- Clients built with an older framework do not see sandboxed servers on their own (see the relay
  below). Unsandboxed servers work exactly as before, with every client.

Clients built with an older framework, such as current OBS releases, can still see a sandboxed server
through `Sandbox/SyphonLegacyRelay.js`, a small script that runs outside the sandbox. It re-posts the
announcements in their original form and gives the server an alias for each older client's port;
frames still go directly from server to client. The app cannot install it: the user copies it into
`~/Library/Application Scripts/<app bundle identifier>/`, and the app starts it with `NSUserUnixTask`.
The app should work without it and present it as an optional add-on for older clients; App Review
has rejected apps that install scripts there themselves. The script's header has the details, and
`startLegacyRelay()` in `Tests/Sandbox/SyphonTestServer.m` shows how an app starts it.

Outside the Mac App Store, the temporary exceptions in
`Tests/Sandbox/Entitlements/SandboxTemporaryExceptions.entitlements` also make a sandboxed server
visible to older clients. They include the undocumented `temporary-exception.sbpl` key, which App Review
does not accept. See `Tests/Sandbox/README.md` for the tests and the findings behind this.
