/*
    SyphonTestServer.m
    Syphon sandbox tests

    A minimal Metal Syphon server. Every frame fills a 256x256 BGRA texture with the low byte of the
    frame counter, so a client can tell distinct frames apart from their pixels.

    usage: SyphonTestServer <name> <seconds> [fps]
    With SYPHON_TEST_RENAME=1 in the environment, the server renames itself to "<name>R" half way.
    With SYPHON_TEST_RELAY=<application group>, it first starts SyphonLegacyRelay.js from its Application
    Scripts folder with NSUserUnixTask, the way a sandboxed app would (see startLegacyRelay below).
    Exit status: 0 if the server was created, 2 if SyphonMetalServer returned nil.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <Syphon/Syphon.h>

/*
 How a sandboxed app starts the relay the user installed in its Application Scripts folder.
 NSUserUnixTask runs the script outside the App Sandbox. The relay exits when its standard input
 closes, so keep the pipe for as long as the app runs.
 */
static NSPipe *startLegacyRelay(NSString *applicationGroup)
{
    NSError *error = nil;
    NSURL *folder = [[NSFileManager defaultManager] URLForDirectory:NSApplicationScriptsDirectory
                                                           inDomain:NSUserDomainMask
                                                  appropriateForURL:nil
                                                             create:YES
                                                              error:&error];
    NSURL *script = [folder URLByAppendingPathComponent:@"SyphonLegacyRelay.js"];
    NSUserUnixTask *task = script ? [[NSUserUnixTask alloc] initWithURL:script error:&error] : nil;
    if (task == nil)
    {
        printf("SERVER relay not started: %s\n", error.localizedDescription.UTF8String);
        return nil;
    }
    NSPipe *input = [NSPipe pipe];
    task.standardInput = input.fileHandleForReading;
    [task executeWithArguments:@[@"--group", applicationGroup] completionHandler:^(NSError *taskError) {
        if (taskError)
        {
            printf("SERVER relay ended: %s\n", taskError.localizedDescription.UTF8String);
        }
    }];
    printf("SERVER relay started from %s\n", script.path.UTF8String);
    return input;
}

int main(int argc, const char * argv[])
{
    @autoreleasepool {
        NSString *name = argc > 1 ? @(argv[1]) : @"SyphonTestServer";
        double seconds = argc > 2 ? atof(argv[2]) : 10.0;
        double fps = argc > 3 ? atof(argv[3]) : 30.0;

        NSPipe *relay = nil;
        if (getenv("SYPHON_TEST_RELAY") && strlen(getenv("SYPHON_TEST_RELAY")) > 0)
        {
            relay = startLegacyRelay(@(getenv("SYPHON_TEST_RELAY")));
        }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                               width:256
                                                                                              height:256
                                                                                           mipmapped:NO];
        descriptor.usage = MTLTextureUsageShaderRead;
        descriptor.storageMode = MTLStorageModeShared;
        id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor];

        SyphonMetalServer *server = [[SyphonMetalServer alloc] initWithName:name device:device options:nil];
        printf("SERVER %s init=%s pid=%d uuid=%s\n", name.UTF8String, server ? "ok" : "nil", getpid(),
               [(NSString *)server.serverDescription[SyphonServerDescriptionUUIDKey] UTF8String]);
        fflush(stdout);
        if (server == nil)
        {
            return 2;
        }

        static uint8_t pixels[256 * 256 * 4];
        __block uint32_t frame = 0;
        __block id<MTLCommandBuffer> last = nil;
        NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:1.0 / fps repeats:YES block:^(NSTimer *t) {
            frame++;
            memset(pixels, (int)(frame & 0xFF), sizeof pixels);
            [texture replaceRegion:MTLRegionMake2D(0, 0, 256, 256) mipmapLevel:0 withBytes:pixels bytesPerRow:256 * 4];
            id<MTLCommandBuffer> commandBuffer = [queue commandBuffer];
            [server publishFrameTexture:texture onCommandBuffer:commandBuffer imageRegion:NSMakeRect(0, 0, 256, 256) flipped:NO];
            [commandBuffer commit];
            last = commandBuffer;
            if (frame % (uint32_t)fps == 0)
            {
                printf("SERVER %s frames=%u hasClients=%d\n", name.UTF8String, frame, server.hasClients);
                fflush(stdout);
            }
        }];
        if (getenv("SYPHON_TEST_RENAME") && atoi(getenv("SYPHON_TEST_RENAME")) == 1)
        {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds / 2]];
            server.name = [name stringByAppendingString:@"R"];
            printf("SERVER %s renamed to %s\n", name.UTF8String, server.name.UTF8String);
            fflush(stdout);
            seconds /= 2;
        }
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
        [timer invalidate];
        [last waitUntilCompleted];
        [server stop];
        printf("SERVER %s stopped frames=%u\n", name.UTF8String, frame);
        fflush(stdout);
        // Let the retire notification go out (and be relayed) before exit
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
        [relay.fileHandleForWriting closeFile];
    }
    return 0;
}
