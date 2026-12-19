#import "AuraFlowLockScreen.h"

// Which video the Lock Screen saver plays, and which still frame it shows
// while that video decodes, for every arrangement of the two places.

static NSURL *root;
static NSURL *userWallpaper;

@interface AuraFlowLockScreen (SourceProbe)
- (NSDictionary *)resolvedConfiguration;
@end

@interface SourceSaver : AuraFlowLockScreen
@end

@implementation SourceSaver
- (NSURL *)applicationSupportURL { return root; }
- (NSURL *)userWallpaperURL { return userWallpaper; }
@end

static NSURL *file(NSString *name) {
    NSURL *url = [root URLByAppendingPathComponent:name];
    [[NSData dataWithBytes:"x" length:1] writeToURL:url atomically:YES];
    return url;
}

static void writeJSON(NSString *name, NSDictionary *value) {
    [[NSJSONSerialization dataWithJSONObject:value options:0 error:nil]
        writeToURL:[root URLByAppendingPathComponent:name] atomically:YES];
}

static void removeFile(NSString *name) {
    [[NSFileManager defaultManager] removeItemAtURL:[root URLByAppendingPathComponent:name] error:nil];
}

static BOOL resolves(NSURL *video, NSURL *fallback) {
    SourceSaver *saver = [[SourceSaver alloc] initWithFrame:NSMakeRect(0, 0, 64, 64) isPreview:YES];
    NSDictionary *resolved = [saver resolvedConfiguration];
    NSString *wantedVideo = video.URLByStandardizingPath.path ?: @"";
    NSString *wantedFallback = fallback.URLByStandardizingPath.path ?: @"";
    BOOL matches = [resolved[@"video_path"] isEqualToString:wantedVideo]
        && [resolved[@"fallback_path"] isEqualToString:wantedFallback];
    if (!matches) {
        fprintf(stderr, "video=%s fallback=%s\n",
            [resolved[@"video_path"] UTF8String], [resolved[@"fallback_path"] UTF8String]);
    }
    return matches;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        [NSApplication sharedApplication];
        root = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]].URLByStandardizingPath;
        [[NSFileManager defaultManager] createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:nil];
        userWallpaper = file(@"user-wallpaper.png");
        NSURL *desktop = file(@"desktop.mov");
        NSURL *lock = file(@"lock.mov");
        NSURL *lockOnly = file(@"lock-only.mov");
        NSURL *desktopFrame = file(@"last_frame.png");
        NSURL *lockFrame = file(@"lock_screen_source_frame.png");

        // One video on both places: the Desktop's video and its frame.
        writeJSON(@"config.json", @{@"video_path": desktop.path, @"show_on_lock_screen": @YES});
        writeJSON(@"last_frame_source.json", @{@"path": desktop.path});
        if (!resolves(desktop, desktopFrame)) return 3;

        // Another video on the Lock Screen beside the Desktop's: the Lock
        // Screen never plays the Desktop's video or shows its frame.
        writeJSON(@"lock_screen_source.json", @{@"path": lock.path});
        removeFile(@"lock_screen_source_frame.json");
        if (!resolves(lock, userWallpaper)) return 4;

        // Its own frame once the app has cached one for it.
        writeJSON(@"lock_screen_source_frame.json", @{@"path": lock.path});
        if (!resolves(lock, lockFrame)) return 5;

        // A frame cached for an earlier Lock Screen video is not this one's.
        writeJSON(@"lock_screen_source_frame.json", @{@"path": lockOnly.path});
        if (!resolves(lock, userWallpaper)) return 6;

        // A new Desktop video leaves the Lock Screen's choice alone.
        NSURL *nextDesktop = file(@"next-desktop.mov");
        writeJSON(@"config.json", @{@"video_path": nextDesktop.path, @"show_on_lock_screen": @YES});
        writeJSON(@"last_frame_source.json", @{@"path": nextDesktop.path});
        writeJSON(@"lock_screen_source_frame.json", @{@"path": lock.path});
        if (!resolves(lock, lockFrame)) return 7;

        // The last frame serves the Lock Screen only when it is that video's.
        removeFile(@"lock_screen_source_frame.json");
        writeJSON(@"last_frame_source.json", @{@"path": lock.path});
        if (!resolves(lock, desktopFrame)) return 8;

        // A video on the Lock Screen alone outranks both.
        writeJSON(@"lock_screen_only_source.json", @{@"path": lockOnly.path});
        if (!resolves(lockOnly, userWallpaper)) return 9;
        writeJSON(@"last_frame_source.json", @{@"path": lockOnly.path});
        if (!resolves(lockOnly, desktopFrame)) return 16;
        writeJSON(@"lock_screen_only_source.json", @{@"path": @"missing.mov"});
        if (!resolves(nil, userWallpaper)) return 17;
        removeFile(@"lock_screen_only_source.json");
        writeJSON(@"lock_screen_source.json", @{@"path": @"missing.mov"});
        if (!resolves(nil, userWallpaper)) return 18;
        writeJSON(@"lock_screen_source.json", @{@"path": lock.path});

        // The Lock Screen setting off shows the user's own wallpaper.
        writeJSON(@"config.json", @{@"video_path": nextDesktop.path, @"show_on_lock_screen": @NO});
        if (!resolves(nil, userWallpaper)) return 10;

        // The Lock Screen's video gone: the Desktop's video plays on both again.
        writeJSON(@"config.json", @{@"video_path": nextDesktop.path, @"show_on_lock_screen": @YES});
        writeJSON(@"last_frame_source.json", @{@"path": nextDesktop.path});
        removeFile(@"lock_screen_source.json");
        if (!resolves(nextDesktop, desktopFrame)) return 11;

        // macOS prewarms and reuses saver views: the idle saver before the
        // password lock, a manual lock, and the view shown again after wake
        // all start an existing instance. Each start must take the Lock
        // Screen's current video, not the one the view was built with.
        SourceSaver *reused = [[SourceSaver alloc] initWithFrame:NSMakeRect(0, 0, 64, 64) isPreview:YES];
        [reused startAnimation];
        if (![[reused valueForKey:@"configurationSignature"] hasPrefix:nextDesktop.URLByStandardizingPath.path]) return 12;
        [reused stopAnimation];
        writeJSON(@"lock_screen_source.json", @{@"path": lock.path});
        writeJSON(@"lock_screen_source_frame.json", @{@"path": lock.path});
        [reused startAnimation];
        if (![[reused valueForKey:@"configurationSignature"] hasPrefix:lock.URLByStandardizingPath.path]) return 13;
        // Unlock, a new Desktop video, then the next lock or wake.
        [reused stopAnimation];
        NSURL *thirdDesktop = file(@"third-desktop.mov");
        writeJSON(@"config.json", @{@"video_path": thirdDesktop.path, @"show_on_lock_screen": @YES});
        [reused startAnimation];
        if (![[reused valueForKey:@"configurationSignature"] hasPrefix:lock.URLByStandardizingPath.path]) return 14;
        // A change while the saver already shows, with its notification
        // late or lost: the periodic refresh picks it up.
        removeFile(@"lock_screen_source.json");
        [reused setValue:@0 forKey:@"configurationCheckedAt"];
        [reused animateOneFrame];
        if (![[reused valueForKey:@"configurationSignature"] hasPrefix:thirdDesktop.URLByStandardizingPath.path]) return 15;
        [reused stopAnimation];

        printf("lock-screen-source-resolved\n");
    }
    return 0;
}
